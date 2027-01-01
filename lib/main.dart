import 'dart:io' show Platform;

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'design_system/instriq_theme.dart';
import 'firebase_options.dart';
import 'l10n/app_localizations.dart';
import 'navigation/router.dart';
import 'screens/app_root.dart';
import 'screens/auth/mfa_challenge_screen.dart';
import 'screens/auth/reset_password_screen.dart';
import 'screens/onboarding_screen.dart';
import 'services/app_version_service.dart';
import 'services/auth_service.dart';
import 'services/connectivity_service.dart';
import 'services/locale_service.dart';
import 'services/offline_cache_service.dart';
import 'services/progress_service.dart';
import 'services/technique_log_service.dart';
import 'services/push_notification_service.dart';
import 'services/reminder_service.dart';
import 'services/supabase_config.dart';
import 'services/sync_queue_service.dart';
import 'services/theme_service.dart';
import 'services/usage_analytics_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await ProgressService.instance.init();
  await TechniqueLogService.instance.init();
  await ThemeService.instance.init();
  await LocaleService.instance.init();
  await ConnectivityService.instance.init();
  await Supabase.initialize(url: supabaseUrl, publishableKey: supabaseAnonKey);
  await SyncQueueService.instance.init();
  try {
    // Las notificaciones son un extra: si Firebase no está disponible en
    // esta plataforma/entorno (p. ej. Windows de escritorio en desarrollo),
    // no debe impedir que la app arranque.
    await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  } catch (_) {}
  runApp(const InstriqApp());
}

class InstriqApp extends StatefulWidget {
  const InstriqApp({super.key});

  @override
  State<InstriqApp> createState() => _InstriqAppState();
}

class _InstriqAppState extends State<InstriqApp> {
  final _navigatorKey = GlobalKey<NavigatorState>();
  // Construido una sola vez: reconstruirlo en cada build tiraría el estado
  // de navegación de las 5 ramas del shell (ver navigation/router.dart).
  late final GoRouter _router = buildRouter(_navigatorKey);

  @override
  void initState() {
    super.initState();
    if (kIsWeb) _logAppOpenFromUtm();
    AuthService.instance.authStateChanges.listen((state) {
      if (state.event == AuthChangeEvent.passwordRecovery) {
        _navigatorKey.currentState?.push(
          MaterialPageRoute(builder: (_) => const ResetPasswordScreen()),
        );
      }
      if (state.event == AuthChangeEvent.signedIn ||
          state.event == AuthChangeEvent.initialSession ||
          state.event == AuthChangeEvent.mfaChallengeVerified) {
        if (state.session != null && AuthService.instance.needsMfaChallenge) {
          // Verificació en dos passos pendent: fins al codi la base de dades
          // no retorna res (schema_v71). La resta es fa a mfaChallengeVerified.
          _showMfaChallenge();
        } else if (state.session != null) {
          PushNotificationService.instance.initForCurrentUser();
          // A diferencia de logLoginEvent, aquí sí interesa tanto en
          // signedIn como en initialSession: el progreso de servidor debe
          // cargarse también al reanudar una sesión persistida, no solo al
          // iniciar sesión de nuevo (sincronizar progreso, prerrequisito de
          // EPIC 8 · Contextual Learning).
          ProgressService.instance.syncFromServer().then((_) => ReminderService.instance.refresh());
        }
      }
      if (state.event == AuthChangeEvent.signedIn) {
        // Solo en signedIn, nunca en initialSession: si no, cada reapertura
        // de la app con sesión persistida contaría como un login nuevo.
        AuthService.instance.logLoginEvent();
      }
      if (state.event == AuthChangeEvent.signedOut) {
        PushNotificationService.instance.unregisterCurrentToken();
        ProgressService.instance.clear();
        OfflineCacheService.instance.clearPrivate();
        ReminderService.instance.cancel();
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // Bienvenida antes que el aviso de versión (si aplica): un usuario
      // completamente nuevo debería ver primero "qué es esto", no un aviso
      // de actualización -- el orden importa aquí, no son independientes.
      await _checkOnboarding();
      if (kIsWeb) return;
      final updateShown = await _checkForUpdate();
      if (!updateShown && Platform.isWindows) await _maybeAskForStoreReview();
    });
  }

  bool _mfaChallengeOpen = false;

  void _showMfaChallenge() {
    if (_mfaChallengeOpen) return;
    _mfaChallengeOpen = true;
    // A l'arrencada (initialSession) el Navigator encara no existeix.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _navigatorKey.currentState?.push(
        MaterialPageRoute(builder: (_) => const MfaChallengeScreen()),
      );
      _mfaChallengeOpen = false;
    });
  }

  /// Conversión landing -> app: lee los utm_* de la URL (si los hay, p. ej.
  /// al llegar desde un enlace "Abre la app" de instriq.org) una sola vez al
  /// arrancar, antes de que el router toque la ruta. Solo web: en el resto de
  /// plataformas no hay URL de la que leer nada.
  void _logAppOpenFromUtm() {
    final params = Uri.base.queryParameters;
    UsageAnalyticsService.instance.recordAppOpen(
      utmSource: params['utm_source'],
      utmMedium: params['utm_medium'],
      utmCampaign: params['utm_campaign'],
    );
  }

  /// Bienvenida de 3 pasos mostrada UNA SOLA VEZ (ver OnboardingScreen) -- no
  /// depende de sesión ni de conexión, así que se comprueba siempre, tanto en
  /// invitado como con cuenta. Mismo patrón que el flag `dismissed_version_notice_*`
  /// de _checkForUpdate: SharedPreferences inline, sin servicio dedicado, para
  /// un flag de un único uso que no necesita reaccionar a nada más.
  Future<void> _checkOnboarding() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('has_seen_onboarding') == true) return;
    final context = _navigatorKey.currentContext;
    if (context == null || !context.mounted) return;
    await _navigatorKey.currentState?.push(
      MaterialPageRoute(builder: (_) => const OnboardingScreen()),
    );
    await prefs.setBool('has_seen_onboarding', true);
  }

  /// Torna true si ha mostrat el diàleg (aleshores no demanem valoració).
  Future<bool> _checkForUpdate() async {
    try {
      final config = await AppVersionService.instance.fetchConfig();
      if (config == null) return false;
      final current = await AppVersionService.instance.currentVersion();
      if (!AppVersionService.instance.isOlderThan(current, config.latestVersion)) return false;

      final prefs = await SharedPreferences.getInstance();
      final dismissedKey = 'dismissed_version_notice_${config.latestVersion}';
      if (prefs.getBool(dismissedKey) == true) return false;

      final context = _navigatorKey.currentContext;
      if (context == null || !context.mounted) return false;
      final l10n = AppLocalizations.of(context)!;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(l10n.newVersionAvailableTitle),
          content: Text(config.message ?? l10n.newVersionDefaultMessage),
          actions: [
            TextButton(
              onPressed: () {
                prefs.setBool(dismissedKey, true);
                Navigator.pop(ctx);
              },
              child: Text(l10n.notNow),
            ),
            FilledButton(
              onPressed: () {
                final url = Platform.isWindows
                    ? 'ms-windows-store://pdp/?ProductId=$_storeProductId'
                    : Platform.isAndroid
                        ? config.androidUrl
                        : config.iosUrl;
                if (url != null) launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
                Navigator.pop(ctx);
              },
              child: Text(l10n.update),
            ),
          ],
        ),
      );
      return true;
    } catch (_) {
      // Si falla la comprobación (sin red, tabla no disponible, etc.) no
      // interrumpimos el arranque de la app por esto.
    }
    return false;
  }

  static const _storeProductId = '9N1SJ4N98FG3';

  /// Windows (Microsoft Store): un sol cop a la vida, quan ja fa 3 dies que
  /// la fa servir i l'ha obert 5 vegades, demana una valoració a la Store.
  /// Amb poques instal·lacions, cada ressenya pesa molt a la fitxa.
  Future<void> _maybeAskForStoreReview() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('store_review_asked') == true) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final firstSeen = prefs.getInt('first_launch_ms') ?? now;
    final launches = (prefs.getInt('launch_count') ?? 0) + 1;
    await prefs.setInt('first_launch_ms', firstSeen);
    await prefs.setInt('launch_count', launches);
    if (launches < 5 || now - firstSeen < const Duration(days: 3).inMilliseconds) return;

    final context = _navigatorKey.currentContext;
    if (context == null || !context.mounted) return;
    final l10n = AppLocalizations.of(context)!;
    await prefs.setBool('store_review_asked', true);
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.storeReviewTitle),
        content: Text(l10n.storeReviewBody),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l10n.notNow)),
          FilledButton(
            onPressed: () {
              launchUrl(Uri.parse('ms-windows-store://review/?ProductId=$_storeProductId'));
              Navigator.pop(ctx);
            },
            child: Text(l10n.storeReviewAction),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.instance.themeMode,
      builder: (context, mode, _) {
        return ValueListenableBuilder<Locale>(
          valueListenable: LocaleService.instance.locale,
          builder: (context, locale, _) {
            return AppRoot(
              child: MaterialApp.router(
                routerConfig: _router,
                onGenerateTitle: (context) => AppLocalizations.of(context)!.appTitle,
                debugShowCheckedModeBanner: false,
                themeMode: mode,
                theme: InstriqTheme.light,
                darkTheme: InstriqTheme.dark,
                locale: locale,
                localizationsDelegates: const [
                  AppLocalizations.delegate,
                  GlobalMaterialLocalizations.delegate,
                  GlobalWidgetsLocalizations.delegate,
                  GlobalCupertinoLocalizations.delegate,
                ],
                supportedLocales: AppLocalizations.supportedLocales,
                // Flutter's Text widgets aren't mouse-selectable by default;
                // this wraps the whole routed app so selection/copy works
                // everywhere without touching every screen individually.
                builder: (context, child) => SelectionArea(child: child!),
              ),
            );
          },
        );
      },
    );
  }
}
