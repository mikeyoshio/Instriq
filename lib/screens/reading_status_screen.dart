import 'package:flutter/material.dart';

import '../design_system/components/instriq_list_item.dart';
import '../design_system/components/instriq_review_queue.dart';
import '../design_system/tokens.dart';
import '../l10n/app_localizations.dart';
import '../models/hospital.dart';
import '../models/reading.dart';
import '../models/team.dart';
import '../services/pdf_export.dart';
import '../services/profile_service.dart';
import '../services/reading_service.dart';
import '../services/team_service.dart';

/// Supervisió: qui ha llegit i entès un contingut, qui no, i qui ho va
/// llegir en una versió anterior a un canvi important (schema_v77).
class ReadingStatusScreen extends StatefulWidget {
  final String refType;
  final String refId;
  final String title;
  final int? versionNumber;

  const ReadingStatusScreen({
    super.key,
    required this.refType,
    required this.refId,
    required this.title,
    this.versionNumber,
  });

  @override
  State<ReadingStatusScreen> createState() => _ReadingStatusScreenState();
}

class _ReadingStatusScreenState extends State<ReadingStatusScreen> {
  List<ReadingStatusRow>? _rows;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final rows = await ReadingService.instance.fetchStatus(widget.refType, widget.refId);
      if (mounted) setState(() => _rows = rows);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _assign() async {
    final changed = await showAssignReadingSheet(context, widget.refType, widget.refId);
    if (changed) {
      setState(() => _rows = null);
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final rows = _rows;
    final dates = MaterialLocalizations.of(context);
    final done = rows?.where((r) => r.state == ReadingState.ok).length ?? 0;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.readingStatusTitle),
        actions: [
          if (rows != null && rows.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.picture_as_pdf_outlined),
              tooltip: l10n.exportPdfAction,
              onPressed: () => exportReadingReportPdf(
                title: widget.title,
                versionNumber: widget.versionNumber ?? 0,
                rows: rows,
                l10n: l10n,
              ),
            ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _assign,
        icon: const Icon(Icons.group_add_outlined),
        label: Text(l10n.readingAssignAction),
      ),
      body: _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(l10n.saveError(_error!))))
          : rows == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 96),
                  children: [
                    Text(widget.title, style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(height: InstriqSpacing.xs),
                    Text(rows.isEmpty ? l10n.readingStatusEmpty : l10n.readingStatusSummary(done, rows.length)),
                    const SizedBox(height: InstriqSpacing.lg),
                    for (final r in rows) ...[
                      InstriqListItem(
                        leading: Icon(
                          switch (r.state) {
                            ReadingState.ok => Icons.task_alt,
                            ReadingState.outdated => Icons.update,
                            ReadingState.pending => Icons.radio_button_unchecked,
                          },
                          color: r.state == ReadingState.ok ? Theme.of(context).colorScheme.primary : null,
                        ),
                        title: r.displayName.isEmpty ? '—' : r.displayName,
                        subtitle: [
                          switch (r.state) {
                            ReadingState.ok => l10n.readingConfirmedOn(
                                dates.formatShortDate(r.confirmedAt ?? DateTime.now()), r.confirmedVersion ?? 0),
                            ReadingState.outdated => l10n.readingStateOutdated(r.confirmedVersion ?? 0),
                            ReadingState.pending => l10n.readingStatePending,
                          },
                          if (r.quizTotal != null) l10n.readingQuizPassed(r.quizTotal!),
                          if (r.via != null && r.via != '—') r.via!,
                          if (r.dueDate != null && r.state != ReadingState.ok)
                            l10n.readingDueBy(dates.formatShortDate(r.dueDate!)),
                        ].join(' · '),
                      ),
                      const SizedBox(height: InstriqSpacing.sm),
                    ],
                  ],
                ),
    );
  }
}

/// Hoja per assignar la lectura a equips i/o persones, amb data límit
/// opcional. Retorna true si s'ha assignat.
Future<bool> showAssignReadingSheet(BuildContext context, String refType, String refId) async {
  final l10n = AppLocalizations.of(context)!;
  final messenger = ScaffoldMessenger.of(context);
  List<Team> teams;
  List<HospitalMember> members;
  try {
    final results = await Future.wait([TeamService.instance.fetchTeams(), ProfileService.instance.fetchMembers()]);
    teams = results[0] as List<Team>;
    members = results[1] as List<HospitalMember>;
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(l10n.saveError(e.toString()))));
    return false;
  }
  if (!context.mounted) return false;
  final selectedTeams = <String>{};
  final selectedUsers = <String>{};
  DateTime? due;
  final ok = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: ListView(
            shrinkWrap: true,
            children: [
              Text(l10n.readingAssignAction, style: Theme.of(ctx).textTheme.titleLarge),
              const SizedBox(height: InstriqSpacing.xs),
              Text(l10n.readingAssignHint),
              const SizedBox(height: InstriqSpacing.lg),
              if (teams.isNotEmpty) ...[
                Text(l10n.readingAssignTeams, style: Theme.of(ctx).textTheme.labelLarge),
                const SizedBox(height: InstriqSpacing.sm),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final t in teams)
                      FilterChip(
                        label: Text(t.name),
                        selected: selectedTeams.contains(t.id),
                        onSelected: (v) => setSheet(() => v ? selectedTeams.add(t.id) : selectedTeams.remove(t.id)),
                      ),
                  ],
                ),
                const SizedBox(height: InstriqSpacing.lg),
              ],
              Text(l10n.readingAssignPeople, style: Theme.of(ctx).textTheme.labelLarge),
              const SizedBox(height: InstriqSpacing.sm),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final m in members)
                    FilterChip(
                      label: Text(m.displayName ?? '—'),
                      selected: selectedUsers.contains(m.id),
                      onSelected: (v) => setSheet(() => v ? selectedUsers.add(m.id) : selectedUsers.remove(m.id)),
                    ),
                ],
              ),
              const SizedBox(height: InstriqSpacing.lg),
              OutlinedButton.icon(
                icon: const Icon(Icons.event_outlined),
                label: Text(due == null
                    ? l10n.readingAssignDueNone
                    : l10n.readingDueBy(MaterialLocalizations.of(ctx).formatShortDate(due!))),
                onPressed: () async {
                  final now = DateTime.now();
                  final picked = await showDatePicker(
                    context: ctx,
                    firstDate: now,
                    lastDate: now.add(const Duration(days: 365)),
                    initialDate: due ?? now.add(const Duration(days: 14)),
                  );
                  setSheet(() => due = picked);
                },
              ),
              const SizedBox(height: InstriqSpacing.lg),
              FilledButton(
                onPressed: selectedTeams.isEmpty && selectedUsers.isEmpty ? null : () => Navigator.pop(ctx, true),
                child: Text(l10n.readingAssignConfirm),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  if (ok != true) return false;
  try {
    await ReadingService.instance.assign(
      refType: refType,
      refId: refId,
      teamIds: selectedTeams.toList(),
      userIds: selectedUsers.toList(),
      dueDate: due,
    );
    messenger.showSnackBar(SnackBar(content: Text(l10n.readingAssignedSnackbar)));
    return true;
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(l10n.saveError(e.toString()))));
    return false;
  }
}

/// Abans d'aprovar una tècnica/protocol, safata o targeta: qui aprova decideix
/// si és un canvi important (cal tornar-ho a llegir) o menor. Llença
/// [ApprovalCancelled] si es cancel·la, perquè la cua no ho doni per aprovat.
Future<void> approveWithReadingChoice(
  BuildContext context, {
  required String refType,
  required String versionId,
  required Future<void> Function() approve,
}) async {
  final l10n = AppLocalizations.of(context)!;
  var important = true;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialog) => AlertDialog(
        title: Text(l10n.approve),
        content: CheckboxListTile(
          value: important,
          onChanged: (v) => setDialog(() => important = v ?? true),
          title: Text(l10n.readingImportantChange),
          subtitle: Text(l10n.readingImportantChangeHint),
          controlAffinity: ListTileControlAffinity.leading,
          contentPadding: EdgeInsets.zero,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(l10n.cancel)),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l10n.approve)),
        ],
      ),
    ),
  );
  if (ok != true) throw const ApprovalCancelled();
  // Sempre, també si és important: podia quedar marcada d'un intent anterior.
  await ReadingService.instance.markVersionMinor(refType, versionId, !important);
  await approve();
}
