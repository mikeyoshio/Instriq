import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../l10n/app_localizations.dart';
import '../screens/auth/accept_invitation_screen.dart';
import '../screens/home_screen.dart';
import '../screens/learn_hub_screen.dart';
import '../screens/omnihub_screen.dart';
import '../screens/team_screen.dart';
import '../screens/tray_link_screen.dart';
import 'app_shell.dart';

/// `AppRoot` nunca exige login: la ruta inicial entra directo al shell, sin
/// ningún `redirect` que gatee por sesión (ver screens/app_root.dart).
///
/// Cada rama del `IndexedStack` lleva su propio `Navigator` (un
/// `navigatorKey` por `StatefulShellBranch`), así el `Navigator.push` normal
/// que ya usan las 33 pantallas existentes sigue funcionando sin cambios
/// dentro de cada destino.
final _homeBranchKey = GlobalKey<NavigatorState>();
final _searchBranchKey = GlobalKey<NavigatorState>();
final _teamBranchKey = GlobalKey<NavigatorState>();
final _learnBranchKey = GlobalKey<NavigatorState>();

GoRouter buildRouter(GlobalKey<NavigatorState> rootNavigatorKey) {
  return GoRouter(
    navigatorKey: rootNavigatorKey,
    initialLocation: '/inicio',
    routes: [
      // Ruta de nivel superior, fuera del shell (StatefulShellRoute de abajo):
      // quien abre el enlace de una invitación por email puede no tener
      // sesión ni pertenecer todavía a ningún espacio -- ver
      // AcceptInvitationScreen y schema_v41_invitations.sql.
      GoRoute(
        path: '/invite/:token',
        builder: (context, state) => AcceptInvitationScreen(token: state.pathParameters['token']!),
      ),
      // El que porten impreses les etiquetes QR (trayQrUrl): no es pot canviar.
      GoRoute(
        path: '/safata/:id',
        redirect: (context, state) => '/inicio/safata/${state.pathParameters['id']}',
      ),
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) => AppShell(navigationShell: navigationShell),
        branches: [
          StatefulShellBranch(
            navigatorKey: _homeBranchKey,
            routes: [
              GoRoute(
                path: '/inicio',
                builder: (context, state) => const HomeScreen(),
                routes: [
                  GoRoute(
                    path: 'safata/:id',
                    builder: (context, state) => TrayLinkScreen(trayId: state.pathParameters['id']!),
                  ),
                ],
              ),
            ],
          ),
          StatefulShellBranch(
            navigatorKey: _searchBranchKey,
            routes: [
              // Omnihub: cerca unificada. El catàleg amb filtres hi és a un toc.
              GoRoute(path: '/buscar', builder: (context, state) => const OmnihubScreen()),
            ],
          ),
          StatefulShellBranch(
            navigatorKey: _teamBranchKey,
            routes: [
              GoRoute(path: '/equipo', builder: (context, state) => const TeamScreen()),
            ],
          ),
          StatefulShellBranch(
            navigatorKey: _learnBranchKey,
            routes: [
              GoRoute(path: '/aprender', builder: (context, state) => const LearnHubScreen()),
            ],
          ),
        ],
      ),
    ],
  );
}

/// Metadatos de los 4 destinos fijos (2.0: Hoy · Buscar · Mi equipo ·
/// Aprender), compartidos entre `NavigationBar` (< 840px) y `NavigationRail`
/// (>= 840px) en [AppShell]. El orden debe coincidir con el de las ramas.
/// Perfil ya no es pestaña: es un botón en la cabecera del shell.
class AppDestination {
  final IconData icon;
  final IconData selectedIcon;
  final String Function(AppLocalizations l10n) label;

  const AppDestination({required this.icon, required this.selectedIcon, required this.label});
}

const appDestinations = [
  AppDestination(icon: Icons.today_outlined, selectedIcon: Icons.today, label: _todayLabel),
  AppDestination(icon: Icons.search_outlined, selectedIcon: Icons.search, label: _searchLabel),
  AppDestination(icon: Icons.groups_outlined, selectedIcon: Icons.groups, label: _teamLabel),
  AppDestination(icon: Icons.school_outlined, selectedIcon: Icons.school, label: _learnLabel),
];

String _todayLabel(AppLocalizations l10n) => l10n.navToday;
String _searchLabel(AppLocalizations l10n) => l10n.navSearch;
String _teamLabel(AppLocalizations l10n) => l10n.navTeam;
String _learnLabel(AppLocalizations l10n) => l10n.navLearn;
