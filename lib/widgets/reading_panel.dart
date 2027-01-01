import 'package:flutter/material.dart';

import '../design_system/tokens.dart';
import '../l10n/app_localizations.dart';
import '../models/reading.dart';
import '../screens/group_document_detail_screen.dart';
import '../screens/preference_card_detail_screen.dart';
import '../screens/tray_detail_screen.dart';
import '../services/group_document_service.dart';
import '../services/preference_card_service.dart';
import '../services/reading_service.dart';
import '../services/tray_service.dart';
import '../services/workspace_service.dart';
import '../screens/reading_questions_screen.dart';
import '../screens/reading_quiz_screen.dart';
import '../screens/reading_status_screen.dart';

/// "Llegit i entès" a la fitxa d'una tècnica/protocol, safata o targeta
/// (schema_v77). Només apareix si a qui mira li han assignat la lectura, o
/// si ja l'havia confirmada.
class ReadingPanel extends StatefulWidget {
  final String refType;
  final String refId;

  /// Aprovador o administrador de l'espai: pot assignar-ho i veure qui ho
  /// ha llegit.
  final bool canSupervise;
  final String title;

  const ReadingPanel({
    super.key,
    required this.refType,
    required this.refId,
    this.canSupervise = false,
    this.title = '',
  });

  @override
  State<ReadingPanel> createState() => _ReadingPanelState();
}

class _ReadingPanelState extends State<ReadingPanel> {
  MyReadingState? _state;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final s = await ReadingService.instance.fetchMyState(widget.refType, widget.refId);
      if (mounted) setState(() => _state = s);
    } catch (_) {
      // Sense grup o sense v77 encara: el panell simplement no surt.
    }
  }

  Future<void> _confirm() async {
    final l10n = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    Future<void> confirm([List<int>? answers]) => ReadingService.instance
        .confirm(widget.refType, widget.refId, _state?.publishedVersion, answers: answers);
    setState(() => _saving = true);
    try {
      final questions = await ReadingService.instance.fetchQuiz(widget.refType, widget.refId);
      if (questions.isEmpty) {
        await confirm();
      } else {
        final done = await navigator.push<bool>(
          MaterialPageRoute(builder: (_) => ReadingQuizScreen(questions: questions, onSubmit: confirm)),
        );
        if (done != true) return;
      }
      messenger.showSnackBar(SnackBar(content: Text(l10n.readingConfirmedSnackbar)));
      await _load();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.saveError(e.toString()))));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final mine = _buildMine(context);
    if (!widget.canSupervise) return mine;
    final l10n = AppLocalizations.of(context)!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        mine,
        Padding(
          padding: const EdgeInsets.only(bottom: InstriqSpacing.md),
          child: Wrap(
            spacing: InstriqSpacing.sm,
            runSpacing: InstriqSpacing.xs,
            children: [
              OutlinedButton.icon(
                icon: const Icon(Icons.group_add_outlined, size: 18),
                label: Text(l10n.readingAssignAction),
                onPressed: () async {
                  if (await showAssignReadingSheet(context, widget.refType, widget.refId)) _load();
                },
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.fact_check_outlined, size: 18),
                label: Text(l10n.readingStatusTitle),
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => ReadingStatusScreen(
                    refType: widget.refType,
                    refId: widget.refId,
                    title: widget.title,
                    versionNumber: _state?.publishedVersion,
                  ),
                )),
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.quiz_outlined, size: 18),
                label: Text(l10n.readingQuestionsTitle),
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => ReadingQuestionsScreen(refType: widget.refType, refId: widget.refId),
                )),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMine(BuildContext context) {
    final s = _state;
    if (s == null) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;

    if (s.state == ReadingState.ok) {
      final when = s.confirmedAt == null ? '' : MaterialLocalizations.of(context).formatShortDate(s.confirmedAt!);
      return Padding(
        padding: const EdgeInsets.only(bottom: InstriqSpacing.md),
        child: Row(
          children: [
            Icon(Icons.task_alt, size: 18, color: scheme.primary),
            const SizedBox(width: InstriqSpacing.sm),
            Expanded(child: Text(l10n.readingConfirmedOn(when, s.confirmedVersion ?? 0))),
          ],
        ),
      );
    }
    if (!s.assigned) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(bottom: InstriqSpacing.md),
      child: Card(
        color: scheme.tertiaryContainer,
        child: Padding(
          padding: const EdgeInsets.all(InstriqSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                s.state == ReadingState.outdated ? l10n.readingOutdatedTitle : l10n.readingPendingTitle,
                style: Theme.of(context).textTheme.titleSmall?.copyWith(color: scheme.onTertiaryContainer),
              ),
              const SizedBox(height: InstriqSpacing.xs),
              Text(l10n.readingPendingBody, style: TextStyle(color: scheme.onTertiaryContainer)),
              const SizedBox(height: InstriqSpacing.md),
              FilledButton.icon(
                onPressed: _saving ? null : _confirm,
                icon: const Icon(Icons.task_alt),
                label: Text(l10n.readingConfirmAction),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Obre la fitxa d'un contingut a partir del seu tipus i id (des de "Pendent
/// de llegir" o del pla d'acollida).
Future<void> openReadingRef(BuildContext context, String refType, String refId) async {
  final navigator = Navigator.of(context);
  final Widget screen;
  switch (refType) {
    case 'group_document':
      final doc = await GroupDocumentService.instance.fetchDocument(refId);
      final role = await WorkspaceService.instance.fetchMyRole(doc.workspaceId);
      screen = GroupDocumentDetailScreen(document: doc, myRole: role);
    case 'tray':
      final tray = await TrayService.instance.fetchTray(refId);
      final role = await WorkspaceService.instance.fetchMyRole(tray.workspaceId);
      screen = TrayDetailScreen(tray: tray, myRole: role);
    case 'preference_card':
      final card = await PreferenceCardService.instance.fetchCard(refId);
      final role = await WorkspaceService.instance.fetchMyRole(card.workspaceId);
      screen = PreferenceCardDetailScreen(card: card, myRole: role);
    default:
      return;
  }
  await navigator.push(MaterialPageRoute(builder: (_) => screen));
}
