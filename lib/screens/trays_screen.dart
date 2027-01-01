import 'dart:async';

import 'package:flutter/material.dart';

import '../design_system/components/instriq_responsive_content.dart';
import '../l10n/app_localizations.dart';
import '../models/tray.dart';
import '../models/workspace.dart';
import '../models/workspace_role.dart';
import '../services/pdf_export.dart';
import '../services/specialty_service.dart';
import '../services/tray_service.dart';
import '../utils/fuzzy_match.dart';
import '../widgets/offline_banner.dart';
import 'tray_detail_screen.dart';
import 'tray_form_screen.dart';

/// Lista de bandejas de instrumental de un espacio. Calcado de
/// [GroupDocumentListScreen].
class TraysScreen extends StatefulWidget {
  final Workspace workspace;
  final WorkspaceRole? myRole;

  const TraysScreen({super.key, required this.workspace, required this.myRole});

  @override
  State<TraysScreen> createState() => _TraysScreenState();
}

class _TraysScreenState extends State<TraysScreen> {
  bool _loading = true;
  String? _error;
  String _query = '';
  bool _fromCache = false;

  // Mismo criterio que CatalogPickerSheet: evita repetir el escaneo difuso
  // en cada tecla dentro de build().
  Timer? _liveSearchDebounce;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _liveSearchDebounce?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await Future.wait([
        TrayService.instance.fetchTrays(widget.workspace.id),
        SpecialtyService.instance.fetchAll(),
      ]);
      _fromCache = TrayService.instance.traysFromCache;
    } catch (e) {
      if (mounted) _error = AppLocalizations.of(context)!.trayLoadError(e.toString());
    }
    if (mounted) setState(() => _loading = false);
  }

  String? _specialtyLabel(TrayVersion? published) {
    if (published == null) return null;
    final specialtyId = published.specialtyId;
    if (specialtyId != null) return SpecialtyService.instance.byId(specialtyId)?.label ?? published.specialty;
    return published.specialty;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    if (_loading) {
      return Scaffold(
        appBar: AppBar(title: Text(l10n.traysTitle)),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    if (_error != null) {
      return Scaffold(
        appBar: AppBar(title: Text(l10n.traysTitle)),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(_error!, textAlign: TextAlign.center),
                const SizedBox(height: 12),
                FilledButton(onPressed: _load, child: Text(l10n.retry)),
              ],
            ),
          ),
        ),
      );
    }

    final trays = TrayService.instance
        .traysOfWorkspace(widget.workspace.id)
        .where((t) => fuzzyContains(t.publishedVersion?.name ?? '', _query))
        .toList();

    final canEdit = widget.myRole?.canEdit ?? false;
    final labels = [
      for (final t in trays)
        if (t.publishedVersion != null) (id: t.id, name: t.publishedVersion!.name),
    ];
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.traysTitle),
        actions: [
          if (labels.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.qr_code_2),
              tooltip: l10n.trayQrLabelsAction,
              onPressed: () => exportTrayLabelsPdf(trays: labels, workspaceName: widget.workspace.name),
            ),
        ],
      ),
      floatingActionButton: canEdit
          ? FloatingActionButton.extended(
              onPressed: () async {
                final saved = await Navigator.of(context).push<bool>(
                  MaterialPageRoute(
                    builder: (_) => TrayFormScreen(workspaceId: widget.workspace.id),
                  ),
                );
                if (saved == true) _load();
              },
              icon: const Icon(Icons.add),
              label: Text(l10n.newTrayLabel),
            )
          : null,
      body: InstriqResponsiveContent(
        child: Column(
        children: [
          if (_fromCache)
            const Padding(
              padding: EdgeInsets.fromLTRB(12, 12, 12, 0),
              child: OfflineBanner(),
            ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: l10n.searchHint(l10n.traysTitle).toLowerCase(),
                border: const OutlineInputBorder(),
              ),
              onChanged: (v) {
                _liveSearchDebounce?.cancel();
                _liveSearchDebounce = Timer(const Duration(milliseconds: 150), () {
                  if (!mounted) return;
                  setState(() => _query = v);
                });
              },
            ),
          ),
          Expanded(
            child: trays.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(l10n.trayEmptyState, textAlign: TextAlign.center),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.all(12),
                    itemCount: trays.length,
                    itemBuilder: (context, index) {
                      final tray = trays[index];
                      final published = tray.publishedVersion;
                      return Card(
                        child: ListTile(
                          title: Text(published?.name ?? l10n.unpublished),
                          subtitle: _specialtyLabel(published) != null ? Text(_specialtyLabel(published)!) : null,
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () async {
                            await Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => TrayDetailScreen(tray: tray, myRole: widget.myRole),
                              ),
                            );
                            _load();
                          },
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
      ),
    );
  }
}
