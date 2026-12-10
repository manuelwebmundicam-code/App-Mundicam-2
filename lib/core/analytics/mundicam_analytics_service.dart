import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:mundicam/core/config/mundicam_debug_vps.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Analítica operativa de MundiCam.
///
/// Es deliberadamente independiente del flujo comercial. Ningún fallo de este
/// servicio puede bloquear login, carrito, presupuestos, pedidos o pagos.
class MundicamAnalyticsService {
  MundicamAnalyticsService._();

  static final MundicamAnalyticsService instance =
      MundicamAnalyticsService._();

  static const String _endpoint =
      'https://www.mundicam.com/wp-json/mundicam-analytics/v1/event';
  static const String _observatoryEndpoint =
      'https://www.mundicam.com/wp-json/mundicam-observatorio/v1/event';
  static const String _installationIdKey =
      'mundicam_analytics_installation_id';
  static const String _firstOpenSentKey =
      'mundicam_analytics_first_open_sent';
  static const String _appTokenKey = 'mundicam_app_token';
  static const String _cartTokenKey = 'mundicam_wp_cart_token';

  static const Duration _requestTimeout = Duration(seconds: 4);
  static const Duration _foregroundSessionGap = Duration(minutes: 30);
  static const Duration _heartbeatInterval = Duration(minutes: 2);

  final Random _random = Random.secure();
  final Expando<String> _trackedRoutes = Expando<String>();
  final Map<String, DateTime> _recentEvents = <String, DateTime>{};

  String? _installationId;
  Future<String>? _installationIdFuture;
  String _sessionId = '';
  int _eventSequence = 0;
  DateTime? _backgroundedAt;
  bool _bootstrapped = false;
  bool _isForeground = true;
  Timer? _heartbeatTimer;
  Future<String>? _appVersionFuture;
  static const Set<String> _performanceOperations = <String>{
    'first_frame','catalog_list','catalog_cached','products_api','search_api',
    'context_search','filters_api','session_me','product_detail','related_api',
  };
  static const Set<String> _performanceOutcomes = <String>{'ok','error','timeout'};
  final List<DateTime> _performanceBudget = <DateTime>[];
  final Map<String, DateTime> _performanceLast = <String, DateTime>{};

  // Muestras limitadas, sin SKU, URLs, parámetros, tokens o textos de error.
  void recordPerformance(String operation, int durationMs, {
    String outcome = 'ok', int? httpStatus,
  }) {
    if (!_bootstrapped || MundicamDebugVps.enabled || !_isForeground ||
        durationMs < 0 || durationMs > 120000 ||
        !_performanceOperations.contains(operation) ||
        !_performanceOutcomes.contains(outcome)) return;
    final now = DateTime.now();
    _performanceBudget.removeWhere((t) => now.difference(t) >= const Duration(minutes: 1));
    final last = _performanceLast[operation];
    if (_performanceBudget.length >= 6 || (last != null && now.difference(last) < const Duration(seconds: 10))) return;
    _performanceBudget.add(now);
    _performanceLast[operation] = now;
    unawaited(track(eventName: 'performance_sample', metadata: <String, dynamic>{
      'operation': operation, 'duration_ms': durationMs, 'outcome': outcome,
      if (httpStatus != null && httpStatus >= 100 && httpStatus <= 599) 'http_status': httpStatus,
    }));
  }

  /// Click on a real campaign, not an impression or a purchase attribution.
  void recordPromotionClick(int promotionId) {
    if (MundicamDebugVps.enabled || !_isForeground ||
        promotionId <= 0 || promotionId >= 2000000000) return;
    unawaited(track(eventName: 'promotion_click', objectId: promotionId,
      metadata: <String, dynamic>{'promotion_id': promotionId},
      dedupeKey: 'promotion_click:$promotionId',
      dedupeWindow: const Duration(seconds: 2),
    ));
  }

  Future<String> _resolvedAppVersion() {
    final pending = _appVersionFuture;
    if (pending != null) return pending;
    final future = _readInstalledVersion();
    _appVersionFuture = future;
    // Retry an unavailable platform version on the next event, never invent it.
    unawaited(future.then<void>((version) {
      if (version == 'unknown' && identical(_appVersionFuture, future)) {
        _appVersionFuture = null;
      }
    }));
    return future;
  }

  Future<String> _readInstalledVersion() async {
    try {
      final info = await PackageInfo.fromPlatform().timeout(
        const Duration(seconds: 5),
      );
      final version = info.version.trim();
      final build = info.buildNumber.trim();
      final combined = '$version+$build';
      if (RegExp(r'^\d+\.\d+\.\d+(?:\.[0-9]+)?\+[A-Za-z0-9.-]+$')
          .hasMatch(combined) && combined.length <= 29) {
        return combined;
      }
    } catch (_) {
      // Nunca sustituir una versión desconocida por una versión inventada.
    }
    return 'unknown';
  }

  Future<String> telemetryVersion() async {
    final version = await _resolvedAppVersion();
    return kReleaseMode ? version : 'QA-$version';
  }

  /// Pulso ligero para contabilizar instalaciones activas, solo en primer plano.
  /// Un fallo de red no afecta al uso de la app ni inicia reintentos agresivos.
  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    if (!_isForeground) return; // En debug también se envían pulsos, marcados QA.
    _heartbeatTimer = Timer.periodic(_heartbeatInterval, (_) {
      if (_isForeground) _sendHeartbeat();
    });
  }

  void _sendHeartbeat() {
    if (!_isForeground || !_bootstrapped) return;
    unawaited(track(
      eventName: 'app_heartbeat',
      dedupeKey: 'app_heartbeat',
      dedupeWindow: const Duration(minutes: 1),
    ));
  }

  String get platform {
    if (Platform.isIOS) return 'ios';
    if (Platform.isAndroid) return 'android';
    return Platform.operatingSystem.toLowerCase();
  }

  String get deviceModel {
    // El ZIP entregado solo contiene lib/ y no permite añadir device_info_plus
    // sin tocar pubspec. Se envía una identificación técnica estable y no PII.
    final raw = Platform.operatingSystemVersion.trim();
    if (raw.isEmpty) return platform;
    return raw.length <= 160 ? raw : raw.substring(0, 160);
  }

  String get sessionId {
    if (_sessionId.isEmpty) {
      _sessionId = _newSessionId();
    }
    return _sessionId;
  }

  Future<String> installationId() {
    final cached = _installationId?.trim() ?? '';
    if (cached.isNotEmpty) return Future<String>.value(cached);
    // All simultaneous startup events use the same installation, including first_open.
    return _installationIdFuture ??= _readInstallationId();
  }

  Future<String> _readInstallationId() async {
    final generated = 'mc_${_randomHex(32)}';
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getString(_installationIdKey)?.trim() ?? '';
      if (stored.isNotEmpty) {
        _installationId = stored;
        return stored;
      }

      _installationId = generated;
      await prefs.setString(_installationIdKey, generated);
      return generated;
    } catch (error) {
      // Incluso si el almacenamiento local falla, la analítica no bloquea la app.
      _installationId = generated;
      if (kDebugMode) {
        debugPrint('⚠️ installation_id en memoria por fallo no crítico: $error');
      }
      return generated;
    }
  }

  Future<Map<String, dynamic>> requestContext() async {
    try {
      return <String, dynamic>{
        'installation_id': await installationId(),
        'platform': platform,
        'app_version': await telemetryVersion(),
        'device_model': deviceModel,
        'session_id': sessionId,
      };
    } catch (error) {
      if (kDebugMode) {
        debugPrint('⚠️ Contexto analítico no crítico: $error');
      }
      return <String, dynamic>{
        'installation_id': _installationId ?? 'mc_${_randomHex(32)}',
        'platform': platform,
        'app_version': await telemetryVersion(),
        'device_model': deviceModel,
        'session_id': sessionId,
      };
    }
  }

  Future<Map<String, dynamic>> enrichPayload(
    Map<String, dynamic> payload,
  ) async {
    try {
      return <String, dynamic>{
        ...payload,
        ...await requestContext(),
      };
    } catch (_) {
      return Map<String, dynamic>.from(payload);
    }
  }

  /// Registra primera apertura y apertura normal sin retrasar la interfaz.
  Future<void> bootstrap() async {
    if (_bootstrapped) return;
    _bootstrapped = true;
    sessionId;
    _startHeartbeat();

    try {
      final prefs = await SharedPreferences.getInstance();
      final firstOpenSent = prefs.getBool(_firstOpenSentKey) ?? false;

      if (!firstOpenSent) {
        final sent = await _sendEvent(eventName: 'first_open');
        if (sent) {
          await prefs.setBool(_firstOpenSentKey, true);
        }
      }

    } catch (_) {
      // Un fallo de first_open no debe impedir el registro de app_open.
    }
    await track(eventName: 'app_open');
    _sendHeartbeat();
  }

  void handleLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _backgroundedAt ??= DateTime.now();
      _isForeground = false;
      _heartbeatTimer?.cancel();
      _heartbeatTimer = null;
      return;
    }

    if (state != AppLifecycleState.resumed) return;
    _isForeground = true;
    if (_bootstrapped) _startHeartbeat();

    final backgroundedAt = _backgroundedAt;
    _backgroundedAt = null;
    if (backgroundedAt == null || !_bootstrapped) return;

    if (DateTime.now().difference(backgroundedAt) >= _foregroundSessionGap) {
      _sessionId = _newSessionId();
      unawaited(track(eventName: 'app_open').whenComplete(_sendHeartbeat));
    } else {
      _sendHeartbeat();
    }
  }

  Future<void> screenView(String screenName) {
    final clean = _cleanEventName(screenName);
    if (clean.isEmpty) return Future<void>.value();
    return track(
      eventName: 'screen_view',
      metadata: <String, dynamic>{'screen': clean},
      dedupeKey: 'screen_view:$clean',
      dedupeWindow: const Duration(seconds: 2),
    );
  }

  /// Se puede llamar desde build(): solo registra una vez por instancia de ruta.
  void trackScreenViewForRoute(BuildContext context, String screenName) {
    final route = ModalRoute.of(context);
    if (route == null) return;
    final clean = _cleanEventName(screenName);
    if (clean.isEmpty || _trackedRoutes[route] == clean) return;
    _trackedRoutes[route] = clean;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(screenView(clean));
    });
  }

  Future<void> track({
    required String eventName,
    String? objectType,
    int? objectId,
    num? value,
    Map<String, dynamic>? metadata,
    String? dedupeKey,
    Duration dedupeWindow = const Duration(milliseconds: 750),
  }) async {
    final cleanEventName = _cleanEventName(eventName);
    if (cleanEventName.isEmpty) return;

    final effectiveDedupeKey = dedupeKey?.trim() ?? '';
    if (effectiveDedupeKey.isNotEmpty &&
        _isRecentDuplicate(effectiveDedupeKey, dedupeWindow)) {
      return;
    }

    try {
      await _sendEvent(
        eventName: cleanEventName,
        objectType: objectType,
        objectId: objectId,
        value: value,
        metadata: metadata,
      );
    } catch (error) {
      if (kDebugMode) {
        debugPrint('⚠️ Evento analítico no crítico $cleanEventName: $error');
      }
    }
  }

  Future<bool> _sendEvent({
    required String eventName,
    String? objectType,
    int? objectId,
    num? value,
    Map<String, dynamic>? metadata,
  }) async {
    // Los builds debug usan la misma ruta de analítica ya existente, pero
    // etiquetados con QA- para que el VPS LOS EXCLUYA de clientes reales.
    // El panel del VPS solo conserva pantallas, SKUs y eventos permitidos.
    // El texto libre de búsqueda se descarta para builds QA.
    final now = DateTime.now().toUtc();
    final telemetryVersion = await this.telemetryVersion();
    final prefs = await SharedPreferences.getInstance();
    final appToken = _firstNonEmpty(<String?>[
      prefs.getString(_appTokenKey),
      prefs.getString(_cartTokenKey),
    ]);

    // En QA no enviar consultas escritas: podrían contener datos privados.
    // La funcionalidad real de búsqueda no cambia; solo su telemetría.
    final analyticsMetadata = !kReleaseMode && eventName == 'search'
        ? <String, dynamic>{'results': metadata?['results']}
        : metadata;

    final body = <String, dynamic>{
      'installation_id': await installationId(),
      'event_name': eventName,
      'platform': platform,
      'app_version': telemetryVersion,
      'device_model': deviceModel,
      'session_id': sessionId,
      'event_id': _newEventId(eventName, now),
      'occurred_at': now.toIso8601String(),
      if ((objectType ?? '').trim().isNotEmpty)
        'object_type': objectType!.trim().toLowerCase(),
      if (objectId != null && objectId > 0) 'object_id': objectId,
      if (value != null) 'value': value,
      if (analyticsMetadata != null && analyticsMetadata.isNotEmpty)
        'metadata': _sanitizeMetadata(analyticsMetadata),
    };

    final headers = <String, String>{
      'Accept': 'application/json',
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': 'no-store',
      'User-Agent': 'MundiCam-App-Flutter/$telemetryVersion',
      if (appToken.isNotEmpty) 'Authorization': 'Bearer $appToken',
    };

    // The direct receiver needs no account token or device model.
    final directMetadata = <String, dynamic>{};
    final rawMeta = analyticsMetadata ?? <String, dynamic>{};
    if (eventName == 'screen_view' && rawMeta['screen'] is String) {
      directMetadata['screen'] = rawMeta['screen'];
    }
    if (const ['product_view', 'add_to_cart', 'remove_from_cart'].contains(eventName) &&
        rawMeta['sku'] is String) {
      directMetadata['sku'] = rawMeta['sku'];
    }
    if (eventName == 'search') {
      if (rawMeta['results'] is int) directMetadata['results'] = rawMeta['results'];
      // Do not send free-text search terms to the new receiver.
    }
    if (eventName == 'performance_sample') {
      for (final key in const ['operation','duration_ms','outcome','http_status']) {
        if (rawMeta.containsKey(key)) directMetadata[key] = rawMeta[key];
      }
    }
    if (eventName == 'promotion_click' && objectId != null && objectId > 0) {
      directMetadata['promotion_id'] = objectId;
    }
    final directBody = <String, dynamic>{
      for (final key in const ['installation_id', 'event_name', 'platform',
        'app_version', 'session_id', 'event_id', 'occurred_at', 'object_id'])
        if (body.containsKey(key)) key: body[key],
      'metadata': directMetadata,
    };
    bool directOk = false;
    try {
      final response = await http.post(Uri.parse(_observatoryEndpoint),
        headers: <String, String>{
          'Accept': 'application/json', 'Content-Type': 'application/json; charset=utf-8',
        }, body: jsonEncode(directBody)).timeout(_requestTimeout);
      if (response.statusCode >= 200 && response.statusCode < 300) {
        final reply = jsonDecode(response.body);
        directOk = reply is Map && reply['success'] == true && reply['accepted'] == true;
      }
      if (kDebugMode) debugPrint('Observatorio QA · $eventName · HTTP ${response.statusCode}');
    } catch (_) {
      if (kDebugMode) debugPrint('Observatorio QA · $eventName · sin respuesta');
    }
    // Keep the original Analytics integration for existing functions. Same event ID
    // means the WordPress bridge stores at most one copy. Heartbeats use only direct.
    if (const ['app_heartbeat','performance_sample','promotion_click'].contains(eventName)) return directOk;
    Future<bool> legacy() async {
      try {
        final response = await http.post(Uri.parse(_endpoint), headers: headers,
          body: jsonEncode(body)).timeout(_requestTimeout);
        return response.statusCode >= 200 && response.statusCode < 300;
      } catch (_) { return false; }
    }
    if (directOk) {
      unawaited(legacy().then<void>((_) {}));
      return true;
    }
    return await legacy();
  }

  Map<String, dynamic> _sanitizeMetadata(Map<String, dynamic> input) {
    const forbiddenKeys = <String>{
      'password',
      'pass',
      'token',
      'app_token',
      'fcm_token',
      'authorization',
      'email',
      'phone',
      'telefono',
      'address',
      'direccion',
      'nif',
      'cif',
      'card',
      'pan',
      'cvv',
    };

    final output = <String, dynamic>{};
    for (final entry in input.entries) {
      final key = entry.key.trim().toLowerCase();
      if (key.isEmpty || forbiddenKeys.contains(key)) continue;
      final value = _sanitizeValue(entry.value, depth: 0);
      if (value != null) output[key] = value;
    }
    return output;
  }

  dynamic _sanitizeValue(dynamic value, {required int depth}) {
    if (value == null || depth > 3) return null;
    if (value is bool || value is num) return value;
    if (value is String) {
      var clean = value.trim();
      if (clean.isEmpty) return '';
      if (RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(clean)) {
        return '[redacted]';
      }
      if (clean.length > 160) clean = clean.substring(0, 160);
      return clean;
    }
    if (value is Iterable) {
      return value
          .take(20)
          .map((item) => _sanitizeValue(item, depth: depth + 1))
          .where((item) => item != null)
          .toList();
    }
    if (value is Map) {
      final converted = <String, dynamic>{};
      for (final entry in value.entries.take(20)) {
        final key = entry.key.toString().trim().toLowerCase();
        if (key.isEmpty) continue;
        final clean = _sanitizeValue(entry.value, depth: depth + 1);
        if (clean != null) converted[key] = clean;
      }
      return converted;
    }
    return _sanitizeValue(value.toString(), depth: depth + 1);
  }

  bool _isRecentDuplicate(String key, Duration window) {
    final now = DateTime.now();
    final previous = _recentEvents[key];
    _recentEvents[key] = now;
    _recentEvents.removeWhere(
      (_, timestamp) => now.difference(timestamp) > const Duration(minutes: 5),
    );
    return previous != null && now.difference(previous) < window;
  }

  String _cleanEventName(String value) {
    return value
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9_\-]'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
  }

  String _newSessionId() {
    return 'session_${DateTime.now().millisecondsSinceEpoch}_${_randomHex(6)}';
  }

  String _newEventId(String eventName, DateTime now) {
    _eventSequence += 1;
    return '${eventName}_${now.microsecondsSinceEpoch}_${_eventSequence}_${_randomHex(4)}';
  }

  String _randomHex(int length) {
    const alphabet = '0123456789abcdef';
    return List<String>.generate(
      length,
      (_) => alphabet[_random.nextInt(alphabet.length)],
      growable: false,
    ).join();
  }

  String _firstNonEmpty(Iterable<String?> values) {
    for (final value in values) {
      final clean = value?.trim() ?? '';
      if (clean.isNotEmpty) return clean;
    }
    return '';
  }
}
