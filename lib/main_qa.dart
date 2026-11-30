import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

// Entrada separada: flutter run --debug -t lib/main_qa.dart
//   --dart-define=MUNDICAM_ANDROID_QA=true
// No importa ApiService, Firebase, analítica, notificaciones ni flujos de compra.
const bool _qaEnabled = bool.fromEnvironment(
  'MUNDICAM_ANDROID_QA',
  defaultValue: false,
);
const String _qaOrigin = 'http://127.0.0.1:8770';
const String _expectedPhp = '1.9.65-r19-marcas-filtros-optin';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kDebugMode || !_qaEnabled) {
    throw StateError('MundiCam QA solo puede abrirse en DEBUG con el flag QA.');
  }
  runApp(const MundiCamQaApp());
}

class _QaClient {
  final Dio dio = Dio(BaseOptions(
    baseUrl: _qaOrigin,
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 35),
    sendTimeout: const Duration(seconds: 10),
    followRedirects: false,
    headers: const {'Accept': 'application/json'},
  ));
  String? _token;
  bool get loggedIn => _token != null;
  void logout() => _token = null;
  Options get _auth => Options(
    followRedirects: false,
    headers: {if (_token != null) 'Authorization': 'Bearer $_token'},
  );

  static Map<String, dynamic> _asMap(dynamic value) =>
      value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};

  Future<String> status() async {
    final res = await dio.get('/wp-json/mundicam-app/v1/status');
    final version = _asMap(res.data)['version']?.toString() ?? '';
    if (version != _expectedPhp) {
      throw StateError('El VPS responde con otra versión: $version');
    }
    return version;
  }

  Future<void> login(String email, String password) async {
    logout();
    if (!email.toLowerCase().endsWith('@mundicam.invalid')) {
      throw StateError('Solo cuentas ficticias @mundicam.invalid, nunca comerciales.');
    }
    if (password.isEmpty) throw StateError('Indica la contraseña de QA.');
    final res = await dio.post('/wp-json/mundicam-app/v1/login',
      data: {'email': email.trim(), 'password': password},
      options: Options(followRedirects: false));
    final body = _asMap(res.data);
    final token = (body['app_token'] ?? _asMap(body['session'])['app_token'])
        ?.toString().trim() ?? '';
    if (body['success'] != true || token.length < 40) {
      throw StateError('El WordPress de pruebas no ha entregado sesión válida.');
    }
    _token = token;
    try {
      final me = await dio.get('/wp-json/mundicam-app/v1/me', options: _auth);
      if (_asMap(me.data)['success'] != true) throw StateError('Sesión QA no validada.');
    } catch (_) {
      logout();
      rethrow;
    }
  }

  Future<({List<_QaItem> categories, int brands, bool legacyBrandAbsent})> catalog() async {
    if (!loggedIn) throw StateError('Inicia sesión primero con una cuenta QA.');
    final responses = await Future.wait([
      dio.get('/wp-json/mundicam-app/v1/categories',
        queryParameters: {'hide_empty': 1}, options: _auth),
      dio.get('/wp-json/mundicam-app/v1/brands',
        queryParameters: {'hide_empty': 1}, options: _auth),
    ]);
    final cats = _asMap(responses[0].data)['categories'];
    final brands = _asMap(responses[1].data)['brands'];
    if (cats is! List || brands is! List) {
      throw StateError('Respuesta de categorías/marcas no válida.');
    }
    final categories = <_QaItem>[];
    for (final raw in cats) {
      final item = _asMap(raw);
      final id = int.tryParse('${item['id']}') ?? 0;
      if (id > 0) categories.add(_QaItem(id, '${item['name'] ?? id}'));
    }
    final noLegacy = brands.every((b) => _asMap(b)['taxonomy'] != 'pa_marcas');
    return (categories: categories, brands: brands.length, legacyBrandAbsent: noLegacy);
  }

  Future<_QaResult> measure(int categoryId) async {
    if (!loggedIn || categoryId <= 0) throw StateError('Selecciona una categoría QA.');
    const filters = '/wp-json/mundicam/v1/catalog-filters';
    final baseParams = {'category_id': categoryId, 'include_subcategories': 1};
    final legacyClock = Stopwatch()..start();
    final old = await dio.get(filters, queryParameters: baseParams, options: _auth);
    legacyClock.stop();
    final fastClock = Stopwatch()..start();
    final fast = await dio.get(filters,
      queryParameters: {...baseParams, 'facets_only': 1}, options: _auth);
    fastClock.stop();
    final hitClock = Stopwatch()..start();
    final again = await dio.get(filters,
      queryParameters: {...baseParams, 'facets_only': 1}, options: _auth);
    hitClock.stop();
    final productsClock = Stopwatch()..start();
    final page = await dio.get('/wp-json/mundicam-app/v1/products',
      queryParameters: {'category_id': categoryId, 'category': categoryId,
        'orderby': 'price_asc', 'page': 1, 'per_page': 10}, options: _auth);
    productsClock.stop();

    Map<String, dynamic> filtersData(dynamic response) {
      final root = _asMap(response);
      if (root['success'] != true) throw StateError('Endpoint de filtros con error.');
      final nested = _asMap(root['data']);
      final data = nested['filters'] is List ? nested : root;
      if (data['filters'] is! List) throw StateError('Respuesta de filtros inválida.');
      return data;
    }
    final oldData = filtersData(old.data);
    final fastData = filtersData(fast.data);
    final groupsOld = <String, String>{};
    final groupsFast = <String, String>{};
    String signature(dynamic raw) {
      final g = _asMap(raw);
      final options = (g['options'] is List ? g['options'] as List : <dynamic>[])
          .map((raw) { final x = _asMap(raw); return '${x['id']}|${x['slug']}|${x['count']}'; })
          .toList()..sort();
      return options.join(';');
    }
    for (final g in oldData['filters'] as List) {
      final entry = _asMap(g);
      groupsOld['${entry['taxonomy']}'] = signature(g);
    }
    for (final g in fastData['filters'] as List) {
      final entry = _asMap(g);
      groupsFast['${entry['taxonomy']}'] = signature(g);
    }
    final legacyPreserved = groupsOld.entries.every(
      (g) => groupsFast[g.key] == g.value);
    final noLegacyBrand = !groupsOld.containsKey('pa_marcas') &&
        !groupsFast.containsKey('pa_marcas');
    final productMap = _asMap(page.data);
    final products = productMap['products'];
    if (products is! List || productMap['success'] != true) {
      throw StateError('Respuesta de productos inválida.');
    }
    return _QaResult(
      oldMs: legacyClock.elapsedMilliseconds,
      fastMs: fastClock.elapsedMilliseconds,
      cachedMs: hitClock.elapsedMilliseconds,
      productsMs: productsClock.elapsedMilliseconds,
      total: int.tryParse('${fastData['total_products']}') ?? 0,
      pageCount: products.length,
      legacyGroups: groupsOld.length,
      fastGroups: groupsFast.length,
      sameTotal: '${oldData['total_products']}' == '${fastData['total_products']}',
      legacyPreserved: legacyPreserved,
      noLegacyBrand: noLegacyBrand,
      skipsAggregates: fastData.containsKey('price_range') &&
          fastData['price_range'] == null &&
          fastData.containsKey('stock_filter') && fastData['stock_filter'] == null,
      cacheHit: _asMap(again.data)['from_cache'] == true,
    );
  }
}

class _QaItem {
  const _QaItem(this.id, this.name);
  final int id;
  final String name;
}

class _QaResult {
  const _QaResult({required this.oldMs, required this.fastMs,
    required this.cachedMs, required this.productsMs, required this.total,
    required this.pageCount, required this.legacyGroups, required this.fastGroups,
    required this.sameTotal, required this.legacyPreserved,
    required this.noLegacyBrand, required this.skipsAggregates,
    required this.cacheHit});
  final int oldMs, fastMs, cachedMs, productsMs, total, pageCount,
      legacyGroups, fastGroups;
  final bool sameTotal, legacyPreserved, noLegacyBrand,
      skipsAggregates, cacheHit;
  bool get passed => sameTotal && legacyPreserved && noLegacyBrand &&
      skipsAggregates && cacheHit && total > 0;
}

class MundiCamQaApp extends StatelessWidget {
  const MundiCamQaApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'MundiCam · VPS QA',
    debugShowCheckedModeBanner: true,
    theme: ThemeData(useMaterial3: true, colorSchemeSeed: const Color(0xFF16528A)),
    home: const _QaHome(),
  );
}

class _QaHome extends StatefulWidget {
  const _QaHome();
  @override
  State<_QaHome> createState() => _QaHomeState();
}

class _QaHomeState extends State<_QaHome> {
  final _client = _QaClient();
  final _email = TextEditingController();
  final _password = TextEditingController();
  List<_QaItem> _categories = [];
  int? _selected;
  bool _busy = false;
  String _message = 'Solo laboratorio VPS · Sin Firebase ni pedidos';
  String _brandMessage = '';
  _QaResult? _result;

  Future<void> _run(Future<void> Function() job) async {
    if (_busy) return;
    setState(() { _busy = true; _message = 'Comprobando…'; });
    try {
      await job();
    } catch (error) {
      String safe;
      if (error is DioException) {
        safe = 'Error de conexión HTTP ${error.response?.statusCode ?? 'sin respuesta'}. '
            'Comprueba túnel SSH, adb reverse y WordPress QA.';
      } else if (error is StateError) {
        safe = error.message.toString();
      } else {
        safe = 'No se ha podido completar la prueba. Revisa la consola de Android Studio.';
      }
      if (mounted) setState(() { _message = safe; });
    } finally {
      if (mounted) setState(() { _busy = false; });
    }
  }

  @override
  void dispose() {
    _email.dispose(); _password.dispose(); _client.logout(); super.dispose();
  }

  Widget _section(String title) => Padding(
    padding: const EdgeInsets.only(top: 19, bottom: 8),
    child: Text(title, style: Theme.of(context).textTheme.titleMedium));

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('MundiCam · Android QA VPS')),
    body: ListView(padding: const EdgeInsets.all(18), children: [
      const Text('PRUEBAS AISLADAS · ENTORNO SEPARADO · http://127.0.0.1:8770',
        style: TextStyle(fontWeight: FontWeight.bold, color: Colors.deepOrange)),
      _section('1. Comprobar PHP del VPS'),
      FilledButton.tonal(key: const Key('qa_status_button'), onPressed: _busy ? null : () => _run(() async {
        final v = await _client.status();
        setState(() => _message = 'Conexión correcta: $v');
      }), child: const Text('Comprobar WordPress QA')),
      _section('2. Iniciar sesión con usuario ficticio'),
      TextField(controller: _email, keyboardType: TextInputType.emailAddress,
        decoration: const InputDecoration(labelText: 'Email QA @mundicam.invalid')),
      TextField(controller: _password, obscureText: true,
        decoration: const InputDecoration(labelText: 'Contraseña exclusiva QA')),
      const SizedBox(height: 8),
      FilledButton(key: const Key('qa_login_button'), onPressed: _busy ? null : () => _run(() async {
        await _client.login(_email.text, _password.text);
        _password.clear();
        setState(() => _message = 'Sesión QA verificada. No es una cuenta comercial real.');
      }), child: const Text('Entrar en QA')),
      _section('3. Categorías y marcas de prueba'),
      OutlinedButton(onPressed: !_client.loggedIn || _busy ? null : () => _run(() async {
        final data = await _client.catalog();
        setState(() {
          _categories = data.categories;
          _selected = _categories.isEmpty ? null : _categories.first.id;
          _brandMessage = '${data.brands} marcas; '
              'pa_marcas excluida: ${data.legacyBrandAbsent ? 'SÍ' : 'NO'}';
          _message = '${_categories.length} categorías QA cargadas';
        });
      }), child: const Text('Cargar categorías y marcas')),
      if (_brandMessage.isNotEmpty) Text(_brandMessage),
      if (_categories.isNotEmpty)
        DropdownButtonFormField<int>(
          value: _selected,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Categoría a medir'),
          items: _categories.map((c) => DropdownMenuItem(
            value: c.id, child: Text('${c.name} (#${c.id})', overflow: TextOverflow.ellipsis))).toList(),
          onChanged: _busy ? null : (n) => setState(() => _selected = n),
        ),
      _section('4. Comparar filtros y productos'),
      FilledButton(onPressed: !_client.loggedIn || _busy || _selected == null
        ? null : () => _run(() async {
          final result = await _client.measure(_selected!);
          setState(() { _result = result; _message = result.passed
            ? 'Prueba técnica superada para la categoría QA'
            : 'Hay discrepancias; NO publicar a producción'; });
        }), child: const Text('Medir filtros normales y rápidos')),
      if (_result != null) Card(child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Filtros tradicionales: ${_result!.oldMs} ms'),
          Text('Filtros rápidos: ${_result!.fastMs} ms'),
          Text('Segunda petición rápida (caché): ${_result!.cachedMs} ms'),
          Text('Productos precio ascendente: ${_result!.productsMs} ms'),
          Text('Total productos: ${_result!.total} · Primera página: ${_result!.pageCount}'),
          Text('Grupos: ${_result!.legacyGroups} tradicionales / ${_result!.fastGroups} rápidos'),
          Text('Mismo total: ${_result!.sameTotal}'),
          Text('Facetas tradicionales conservadas: ${_result!.legacyPreserved}'),
          Text('Sin pa_marcas: ${_result!.noLegacyBrand}'),
          Text('Sin agregados de precio/stock: ${_result!.skipsAggregates}'),
          Text('Caché rápida: ${_result!.cacheHit}'),
        ]))),
      const SizedBox(height: 14),
      if (_busy) const LinearProgressIndicator(),
      Text(_message, style: const TextStyle(fontWeight: FontWeight.w600)),
      const SizedBox(height: 12),
      OutlinedButton(onPressed: () => setState(() {
        _client.logout(); _categories = []; _selected = null; _result = null;
        _password.clear(); _message = 'Sesión local QA cerrada';
      }), child: const Text('Cerrar sesión QA')),
      const SizedBox(height: 24),
      const Text('Esta pantalla NO es la app comercial. No comprueba pagos, '
        'presupuestos, Firebase, Flycart ni el catálogo real.',
        style: TextStyle(fontSize: 12)),
    ]),
  );
}
