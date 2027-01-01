import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/app_localizations.dart';
import '../services/group_document_service.dart';

/// El PDF original d'una tècnica o protocol (schema_v83).
class DocumentAttachmentTile extends StatefulWidget {
  final String path;
  final String? name;
  final VoidCallback? onRemove;

  const DocumentAttachmentTile({super.key, required this.path, this.name, this.onRemove});

  @override
  State<DocumentAttachmentTile> createState() => _DocumentAttachmentTileState();
}

class _DocumentAttachmentTileState extends State<DocumentAttachmentTile> {
  String? _url;
  DateTime? _fetchedAt;

  /// L'enllaç es demana abans de tocar: al navegador, obrir una pestanya
  /// després d'esperar la xarxa es bloqueja com a finestra emergent.
  @override
  void initState() {
    super.initState();
    _prepare().catchError((_) {});
  }

  @override
  void didUpdateWidget(DocumentAttachmentTile old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path) {
      _url = null;
      _prepare().catchError((_) {});
    }
  }

  Future<void> _prepare() async {
    final path = widget.path;
    final url = await GroupDocumentService.instance.attachmentUrl(path);
    if (path != widget.path) return;
    _url = url;
    _fetchedAt = DateTime.now();
  }

  Future<void> _open() async {
    final l10n = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.of(context);
    try {
      // Caduca al cap d'una hora.
      if (_url == null || DateTime.now().difference(_fetchedAt!) > const Duration(minutes: 50)) await _prepare();
      await launchUrl(Uri.parse(_url!), mode: LaunchMode.externalApplication);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.genericError(e.toString()))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Card(
      child: ListTile(
        leading: const Icon(Icons.picture_as_pdf_outlined),
        title: Text(l10n.attachmentTitle),
        subtitle: widget.name == null ? null : Text(widget.name!),
        trailing: widget.onRemove == null
            ? const Icon(Icons.open_in_new)
            : IconButton(icon: const Icon(Icons.close), tooltip: l10n.remove, onPressed: widget.onRemove),
        onTap: _open,
      ),
    );
  }
}
