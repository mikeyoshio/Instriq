import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../models/tray.dart';
import '../models/workspace_role.dart';
import '../services/auth_service.dart';
import '../services/tray_service.dart';
import '../services/workspace_service.dart';
import 'auth/sign_in_screen.dart';
import 'tray_detail_screen.dart';

/// El que obre el codi QR d'una safata. Qui pot veure-la ho decideix el
/// servidor: l'etiqueta només porta l'identificador.
class TrayLinkScreen extends StatefulWidget {
  final String trayId;

  const TrayLinkScreen({super.key, required this.trayId});

  @override
  State<TrayLinkScreen> createState() => _TrayLinkScreenState();
}

class _TrayLinkScreenState extends State<TrayLinkScreen> {
  late Future<(Tray, WorkspaceRole?)> _future = _load();

  Future<(Tray, WorkspaceRole?)> _load() async {
    final tray = await TrayService.instance.fetchTray(widget.trayId);
    return (tray, await WorkspaceService.instance.fetchMyRole(tray.workspaceId));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return FutureBuilder(
      future: _future,
      builder: (context, snapshot) {
        final data = snapshot.data;
        if (data != null) return TrayDetailScreen(tray: data.$1, myRole: data.$2);
        final signedIn = AuthService.instance.currentUser != null;
        return Scaffold(
          appBar: AppBar(title: Text(l10n.traysTitle)),
          body: Center(
            child: !snapshot.hasError
                ? const CircularProgressIndicator()
                : Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(signedIn ? l10n.trayLinkNoAccess : l10n.trayLinkSignIn, textAlign: TextAlign.center),
                        const SizedBox(height: 16),
                        FilledButton(
                          onPressed: () async {
                            if (!signedIn) {
                              await Navigator.of(context)
                                  .push(MaterialPageRoute(builder: (_) => const SignInScreen()));
                            }
                            if (mounted) setState(() => _future = _load());
                          },
                          child: Text(signedIn ? l10n.retry : l10n.signInTitle),
                        ),
                      ],
                    ),
                  ),
          ),
        );
      },
    );
  }
}
