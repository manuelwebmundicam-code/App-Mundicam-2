import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:mundicam/core/config/mundicam_debug_vps.dart';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mundicam/firebase_options.dart';
import 'package:mundicam/shared/theme/app_theme.dart';
import 'package:mundicam/core/cache/category_cache_service.dart';
import 'package:mundicam/core/cache/storage_cache_service.dart';
import 'package:mundicam/core/cache/home_warmup_state.dart';
import 'package:mundicam/core/notifications/notification_service.dart';
import 'package:mundicam/core/network/api_service.dart';
import 'package:mundicam/core/analytics/mundicam_analytics_service.dart';
import 'package:mundicam/core/config/force_update_service.dart';
import 'package:mundicam/core/config/update_announcement_service.dart';
import 'package:mundicam/features/system/presentation/pages/force_update_page.dart';
import 'package:mundicam/features/system/presentation/widgets/update_announcement_gate.dart';
import 'package:mundicam/features/auth/presentation/pages/login_page.dart';
import 'package:mundicam/app/main_screen.dart';
import 'package:mundicam/features/catalog/presentation/providers/category_provider.dart';
import 'package:mundicam/features/training/presentation/providers/academy_provider.dart';

final authStateProvider = StreamProvider<User?>((ref) {
  return FirebaseAuth.instance.authStateChanges();
});

Future<void> ensureFirebaseReady() async {
  try {
    if (Firebase.apps.isNotEmpty) {
      Firebase.app();
      debugPrint('✅ Firebase ya estaba inicializado');
      return;
    }

    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );

    debugPrint('✅ Firebase inicializado correctamente');
  } on FirebaseException catch (e) {
    if (e.code == 'duplicate-app') {
      Firebase.app();
      debugPrint('✅ Firebase ya estaba inicializado');
      return;
    }
    rethrow;
  }
}

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  try {
    await ensureFirebaseReady();
  } catch (e) {
    debugPrint('⚠️ Firebase background init ignorado: $e');
  }

  debugPrint('📩 FCM background title: ${message.notification?.title}');
  debugPrint('📩 FCM background body: ${message.notification?.body}');
  debugPrint('📩 FCM background data: ${message.data}');

  try {
    await NotificationService.handleBackgroundRemoteMessage(message);
  } catch (e) {
    debugPrint('⚠️ No se pudo procesar FCM background: $e');
  }
}

final _mundicamAnalyticsLifecycleObserver =
    _MundicamAnalyticsLifecycleObserver();

StreamSubscription<dynamic>? _remoteConfigUpdateSubscription;

class _MundicamAnalyticsLifecycleObserver with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    MundicamAnalyticsService.instance.handleLifecycleState(state);
  }
}

Future<void> main() async {
  final startupWatch = Stopwatch()..start();
  WidgetsFlutterBinding.ensureInitialized();
  if (MundicamDebugVps.enabled) {
    // flutter run -> main.dart real; Debug solo WordPress del VPS.
    HttpOverrides.global = MundicamOnlyVpsHttpOverrides();
    debugPrint('MUNDICAM_MAIN_VPS_ACTIVE ${MundicamDebugVps.baseUrl}');
    unawaited(MundicamDebugVps.verifyVersion().catchError((Object error) {
      debugPrint('MUNDICAM_MAIN_VPS_CONNECTION_ERROR $error');
    }));
    final prefs = await SharedPreferences.getInstance();
    const stamp = 'mundicam_main_backend_debug_vps_1965';
    if (prefs.getBool(stamp) != true) {
      await ApiService().clearWordPressSession();
      await prefs.remove('vps1965_remembered_email');
      await prefs.remove('vps1965_remember_me_enabled');
      await prefs.setBool(stamp, true);
      debugPrint('MUNDICAM_MAIN_VPS_SESSION_RESET_ONCE');
    }
    // Se inicializa Firebase solo para las dependencias UI existentes.
    // No arrancar mensajes push, Remote Config ni sincronizaciones con producción.
    try {
      await ensureFirebaseReady().timeout(const Duration(seconds: 8));
      await FirebaseAuth.instance.signOut(); // evita conservar usuario comercial en emulador
    } catch (e) {
      debugPrint('MUNDICAM_MAIN_VPS Firebase UI no disponible: $e');
    }
  }
  await HomeWarmupState.initialize();
  if (!MundicamDebugVps.enabled) {
    WidgetsBinding.instance.addObserver(_mundicamAnalyticsLifecycleObserver);
    unawaited(MundicamAnalyticsService.instance.bootstrap());
  }

  FlutterError.onError = (FlutterErrorDetails details) {
    FlutterError.presentError(details);
    debugPrint('❌ Error Flutter no controlado: ${details.exceptionAsString()}');
  };

  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    debugPrint('❌ Error nativo/release no controlado: $error');
    debugPrintStack(stackTrace: stack);
    return true;
  };

  ErrorWidget.builder = (FlutterErrorDetails details) {
    return Material(
      color: Colors.white,
      child: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: const [
                Icon(
                  Icons.warning_amber_rounded,
                  color: AppColors.primary,
                  size: 44,
                ),
                SizedBox(height: 14),
                Text(
                  'No se pudo cargar esta pantalla.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Oswald',
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: AppColors.textPrimary,
                  ),
                ),
                SizedBox(height: 8),
                Text(
                  'Cierra la app y vuelve a intentarlo. Si continúa, contacta con MundiCam.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  };

  // El handler debe registrarse al arrancar, pero Firebase/Remote Config no
  // deben retrasar el primer frame de iOS. La interfaz se muestra primero.
  if (!MundicamDebugVps.enabled) {
    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
  }
  runApp(const ProviderScope(child: MyApp()));
  if (!MundicamDebugVps.enabled) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      startupWatch.stop();
      MundicamAnalyticsService.instance.recordPerformance(
        'first_frame', startupWatch.elapsedMilliseconds,
      );
    });
    unawaited(_postRunAppBootstrap());
  }
}

Future<void> _postRunAppBootstrap() async {
  var firebaseReady = false;

  try {
    await ensureFirebaseReady().timeout(const Duration(seconds: 12));
    firebaseReady = true;
    debugPrint('✅ Handler FCM background registrado para Android/iOS');
  } catch (e) {
    debugPrint('⚠️ Firebase no disponible al arrancar; la app continúa: $e');
  }

  if (firebaseReady) {
    try {
      final remoteConfig = FirebaseRemoteConfig.instance;
      await remoteConfig.setConfigSettings(
        RemoteConfigSettings(
          fetchTimeout: const Duration(seconds: 10),
          minimumFetchInterval: const Duration(hours: 12),
        ),
      );
      await remoteConfig.setDefaults({
        'api_base_url': 'https://www.mundicam.com',

        // Mecanismo de actualización mínima preparado pero DESACTIVADO.
        // Solo bloqueará cuando force_update_enabled=true y todos los
        // parámetros obligatorios estén correctamente configurados.
        ForceUpdateService.enabledKey: false,
        ForceUpdateService.minAndroidVersionKey: '',
        ForceUpdateService.minIosVersionKey: '',
        ForceUpdateService.androidStoreUrlKey: '',
        ForceUpdateService.iosStoreUrlKey: '',
        ForceUpdateService.titleKey: '',
        ForceUpdateService.messageKey: '',
        ForceUpdateService.buttonLabelKey: '',

        // Aviso opcional para usuarios que están una versión por detrás.
        // No bloquea: solo informa y permite "Más tarde".
        UpdateAnnouncementService.enabledKey: false,
        UpdateAnnouncementService.latestAndroidVersionKey: '',
        UpdateAnnouncementService.latestIosVersionKey: '',
        UpdateAnnouncementService.titleKey: '',
        UpdateAnnouncementService.point1Key: '',
        UpdateAnnouncementService.point2Key: '',
        UpdateAnnouncementService.point3Key: '',
        UpdateAnnouncementService.moreTextKey: '',
        UpdateAnnouncementService.updateButtonLabelKey: '',
        UpdateAnnouncementService.laterButtonLabelKey: '',
      });

      // Evalúa primero los últimos valores activados que Firebase pudiera
      // tener guardados localmente y luego vuelve a evaluar tras el fetch.
      await ForceUpdateService.instance.evaluate(remoteConfig);
      await UpdateAnnouncementService.instance.evaluate(remoteConfig);

      await remoteConfig.fetchAndActivate().timeout(
        const Duration(seconds: 12),
      );

      await ForceUpdateService.instance.evaluate(remoteConfig);
      await UpdateAnnouncementService.instance.evaluate(remoteConfig);

      // Observador en tiempo real: si se cambia la versión mínima o el
      // interruptor de actualización en Firebase, la app vuelve a evaluar
      // el bloqueo sin necesidad de reiniciarse. activate() aplica los
      // valores recibidos y ForceUpdateGate reacciona vía ValueNotifier.
      _remoteConfigUpdateSubscription ??= remoteConfig.onConfigUpdated.listen(
        (_) async {
          try {
            await remoteConfig.activate();
            await ForceUpdateService.instance.evaluate(remoteConfig);
            await UpdateAnnouncementService.instance.evaluate(remoteConfig);
            debugPrint(
              '✅ Remote Config actualizado: bloqueo y aviso reevaluados',
            );
          } catch (e) {
            // Fail-open: un problema de Remote Config nunca debe bloquear
            // accidentalmente la aplicación.
            debugPrint('⚠️ No se pudo reevaluar Remote Config en tiempo real: $e');
          }
        },
        onError: (Object error) {
          debugPrint('⚠️ Observador Remote Config no crítico: $error');
        },
      );

      debugPrint('✅ Remote Config inicializado correctamente');
    } catch (e) {
      debugPrint('⚠️ Remote Config no crítico: $e');
    }

    try {
      await NotificationService()
          .initialize()
          .timeout(const Duration(seconds: 15), onTimeout: () {
        debugPrint(
          '⚠️ Inicialización FCM tardó demasiado. Se reintentará después.',
        );
      });
    } catch (e) {
      debugPrint('⚠️ Error inicializando notificaciones: $e');
    }
  }

  try {
    final api = ApiService();
    if (await api.hasStoredWordPressSession()) {
      await _precargarDatos();
    } else {
      debugPrint('ℹ️ Sin sesión MundiCam App API. Se omite precarga protegida.');
    }
  } catch (e) {
    debugPrint('⚠️ Bootstrap posterior al arranque no crítico: $e');
  }
}

Future<void> _precargarDatos() async {
  try {
    final apiService = ApiService();
    final cache = CategoryCacheService();

    final catDisco = await StorageCacheService.getCachedData('categorias');

    if (catDisco != null) {
      debugPrint('⚡ Categorías desde disco');
      return;
    }

    if (cache.getCachedCategories() == null) {
      debugPrint('📦 Precargando categorías App API...');

      final categorias = await apiService.getCategorias(parentOnly: true);
      final categoriasPrincipales =
          categorias.where((c) => c.parent == 0).toList();

      cache.cacheCategories(categoriasPrincipales);

      await StorageCacheService.cacheData(
        'categorias',
        categoriasPrincipales.map((c) {
          return {
            'id': c.id,
            'name': c.name,
            'slug': c.slug,
            'parent': c.parent,
            'count': c.count,
          };
        }).toList(),
      );

      debugPrint(
        '✅ Categorías principales precargadas: ${categoriasPrincipales.length}',
      );
    } else {
      debugPrint('📦 Categorías ya en caché');
    }
  } catch (e) {
    debugPrint('⚠️ Error precargando: $e');
  }
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Mundicam',
      theme: AppTheme.lightTheme,
      home: const ForceUpdateGate(
        child: UpdateAnnouncementGate(
          child: AuthWrapper(),
        ),
      ),
    );
  }
}

class ForceUpdateGate extends StatelessWidget {
  final Widget child;

  const ForceUpdateGate({
    super.key,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ForceUpdateState>(
      valueListenable: ForceUpdateService.instance.state,
      builder: (context, updateState, _) {
        if (updateState.required) {
          return ForceUpdatePage(state: updateState);
        }

        return child;
      },
    );
  }
}

class AuthWrapper extends ConsumerStatefulWidget {
  const AuthWrapper({super.key});

  @override
  ConsumerState<AuthWrapper> createState() => _AuthWrapperState();
}

class _AuthWrapperState extends ConsumerState<AuthWrapper> {
  Future<bool>? _sessionFuture;

  @override
  void initState() {
    super.initState();
    _sessionFuture = _validateSession();
  }

  Future<bool> _validateSession() async {
    final api = ApiService();
    final hasStoredToken = await api.hasStoredAppSession();
    final hasAppSession = hasStoredToken
        ? await api
            .validateStoredAppSession()
            .timeout(const Duration(seconds: 15), onTimeout: () {
            debugPrint(
              '⚠️ /me tardó demasiado en arranque. Se entra con el token local y las pantallas reintentarán.',
            );
            return !MundicamDebugVps.enabled;
          })
        : false;

    if (!hasAppSession) {
      if (!MundicamDebugVps.enabled) try {
        await NotificationService().clearDeviceRegistration();
      } catch (e) {
        debugPrint('⚠️ No se pudo limpiar el dispositivo FCM: $e');
      }

      if (Firebase.apps.isNotEmpty) {
        try {
          await FirebaseAuth.instance.signOut();
        } catch (e) {
          debugPrint('⚠️ No se pudo cerrar sesión Firebase: $e');
        }
      }
      await api.clearWordPressSession();
      return false;
    }

    try {
      ref.read(categoriesProvider.future);
      ref.read(academyProvider.notifier);
    } catch (_) {}

    return true;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<bool>(
      future: _sessionFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Scaffold(
            body: Center(
              child: CircularProgressIndicator(color: AppColors.primary),
            ),
          );
        }

        if (snapshot.data == true) {
          return const MainScreen();
        }

        return const LoginPage();
      },
    );
  }
}