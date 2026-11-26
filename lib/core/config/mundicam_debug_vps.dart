import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Misma entrada lib/main.dart. En Debug solo permite WordPress local del VPS.
/// En Release/Profile la app mantiene sus valores comerciales originales.
class MundicamDebugVps {
  MundicamDebugVps._();

  static const bool enabled = false; // Restaurado: nunca redirigir main.dart al VPS de pruebas.
  static const String baseUrl = 'http://10.0.2.2:8770';
  static const String expectedVersion = '1.9.65-r19-marcas-filtros-optin';

  static bool isVpsUri(Uri uri) =>
      uri.scheme == 'http' &&
      uri.host == '10.0.2.2' &&
      uri.port == 8770;

  static Future<void> verifyVersion() async {
    if (!enabled) return;
    final uri = Uri.parse('$baseUrl/wp-json/mundicam-app/v1/status');
    try {
      final response = await http.get(uri).timeout(const Duration(seconds: 9));
      if (response.statusCode != 200) {
        throw StateError('VPS respondió HTTP ${response.statusCode}');
      }
      final decoded = jsonDecode(response.body);
      final version = decoded is Map ? decoded['version']?.toString() : null;
      if (version != expectedVersion) {
        throw StateError('Versión de VPS inesperada: $version');
      }
      debugPrint('MUNDICAM_MAIN_VPS_VERIFIED $version');
    } catch (error) {
      throw StateError(
        'No se puede conectar al WordPress del VPS (puerto 8770). '
        'Comprueba el túnel SSH en Windows. Detalle: $error',
      );
    }
  }
}

/// Bloqueo de red de respaldo en Debug. Incluye clientes HttpClient, Dio(IO)
/// y package:http(IOClient). Ni una petición puede desviarse a producción.
class MundicamOnlyVpsHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.findProxy = (Uri uri) {
      if (MundicamDebugVps.isVpsUri(uri)) return 'DIRECT';
      throw SocketException('Red fuera del VPS bloqueada en Debug: ${uri.host}');
    };
    return client;
  }
}
