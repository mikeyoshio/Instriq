import 'package:flutter/material.dart';

import '../design_system/components/instriq_list_item.dart';
import '../design_system/tokens.dart';
import '../l10n/app_localizations.dart';
import '../models/competency.dart';
import '../models/hospital.dart';
import '../models/reading.dart';
import '../services/auth_service.dart';
import '../services/competency_service.dart';
import '../services/pdf_export.dart';
import '../services/profile_service.dart';
import '../services/reading_service.dart';
import '../widgets/reading_panel.dart';

/// Competències validades (schema_v83): cadascú veu les seves; qui aprova, les
/// de la gent dels seus espais, i les pot validar, renovar o retirar.
class CompetenciesScreen extends StatefulWidget {
  const CompetenciesScreen({super.key});

  @override
  State<CompetenciesScreen> createState() => _CompetenciesScreenState();
}

class _CompetenciesScreenState extends State<CompetenciesScreen> {
  List<Competency>? _items;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final items = await CompetencyService.instance.fetch();
      if (!mounted) return;
      setState(() {
        _items = items;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _validate({Competency? renew}) async {
    final saved = await Navigator.of(context)
        .push<bool>(MaterialPageRoute(builder: (_) => ValidateCompetencyScreen(renew: renew)));
    if (saved == true) _load();
  }

  Future<void> _revoke(Competency c) async {
    final l10n = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(l10n.competencyRevokeConfirm(c.displayName, c.title)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(l10n.cancel)),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l10n.competencyRevoke)),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await CompetencyService.instance.revoke(c.id);
      _load();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.saveError(e.toString()))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final me = AuthService.instance.currentUser?.id;
    final byUser = <String, List<Competency>>{};
    for (final c in _items ?? const <Competency>[]) {
      byUser.putIfAbsent(c.userId, () => []).add(c);
    }
    final users = byUser.keys.toList()..sort((a, b) => (a == me ? 0 : 1) - (b == me ? 0 : 1));
    final canValidate = ProfileService.instance.isAdmin || ProfileService.instance.canApproveAnyWorkspace;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.competenciesTitle)),
      floatingActionButton: canValidate
          ? FloatingActionButton.extended(
              onPressed: _validate,
              icon: const Icon(Icons.verified_outlined),
              label: Text(l10n.competencyValidate),
            )
          : null,
      body: _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(l10n.genericError(_error!))))
          : _items == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 96),
                  children: [
                    Text(l10n.competenciesIntro),
                    const SizedBox(height: InstriqSpacing.lg),
                    if (users.isEmpty) Text(l10n.competenciesEmpty),
                    for (final u in users) ..._person(l10n, byUser[u]!, isMe: u == me),
                  ],
                ),
    );
  }

  List<Widget> _person(AppLocalizations l10n, List<Competency> items, {required bool isMe}) {
    final name = items.first.displayName;
    return [
      Row(
        children: [
          Expanded(
            child: Text(isMe ? l10n.competenciesMine : name, style: Theme.of(context).textTheme.titleMedium),
          ),
          IconButton(
            icon: const Icon(Icons.picture_as_pdf_outlined),
            tooltip: l10n.exportPdfAction,
            onPressed: () => exportCompetenciesPdf(
              personName: name,
              organizationName: ProfileService.instance.organizationName,
              items: items,
              l10n: l10n,
            ),
          ),
        ],
      ),
      for (final c in items) ...[
        InstriqListItem(
          icon: c.state == CompetencyState.ok ? Icons.verified_outlined : Icons.update,
          title: c.title,
          subtitle: competencyDetail(l10n, c, MaterialLocalizations.of(context).formatShortDate),
          onTap: () => openReadingRef(context, c.refType, c.refId),
          trailing: c.canManage
              ? PopupMenuButton<bool>(
                  onSelected: (renew) => renew ? _validate(renew: c) : _revoke(c),
                  itemBuilder: (_) => [
                    PopupMenuItem(value: true, child: Text(l10n.competencyRenew)),
                    PopupMenuItem(value: false, child: Text(l10n.competencyRevoke)),
                  ],
                )
              : null,
        ),
        const SizedBox(height: InstriqSpacing.sm),
      ],
      const SizedBox(height: InstriqSpacing.lg),
    ];
  }
}

/// Qui, què i fins quan. Amb [renew] només es pot canviar la caducitat.
class ValidateCompetencyScreen extends StatefulWidget {
  final Competency? renew;

  const ValidateCompetencyScreen({super.key, this.renew});

  @override
  State<ValidateCompetencyScreen> createState() => _ValidateCompetencyScreenState();
}

class _ValidateCompetencyScreenState extends State<ValidateCompetencyScreen> {
  List<HospitalMember>? _members;
  List<ReadingRef> _content = const [];
  String _filter = '';
  late String? _userId = widget.renew?.userId;
  late String? _refKey = widget.renew == null ? null : '${widget.renew!.refType}:${widget.renew!.refId}';
  DateTime? _validUntil;
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    if (widget.renew == null) _load();
  }

  Future<void> _load() async {
    try {
      final (members, content) =
          await (ProfileService.instance.fetchMembers(), ReadingService.instance.fetchPickableContent()).wait;
      final me = AuthService.instance.currentUser?.id;
      if (!mounted) return;
      setState(() {
        _members = members.where((m) => m.id != me).toList();
        _content = content;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final separator = _refKey!.indexOf(':');
    setState(() => _saving = true);
    try {
      await CompetencyService.instance.validate(
        userId: _userId!,
        refType: _refKey!.substring(0, separator),
        refId: _refKey!.substring(separator + 1),
        validUntil: _validUntil,
      );
      messenger.showSnackBar(SnackBar(content: Text(l10n.competencyValidated)));
      navigator.pop(true);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.saveError(e.toString()))));
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      firstDate: now.add(const Duration(days: 1)),
      lastDate: now.add(const Duration(days: 3653)),
      initialDate: _validUntil ?? now.add(const Duration(days: 730)),
    );
    if (mounted) setState(() => _validUntil = picked);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final renew = widget.renew;
    final labels = Theme.of(context).textTheme.labelLarge;
    final filter = _filter.toLowerCase();
    return Scaffold(
      appBar: AppBar(
        title: Text(renew == null ? l10n.competencyValidate : l10n.competencyRenew),
        actions: [
          TextButton(
            onPressed: _saving || _userId == null || _refKey == null ? null : _save,
            child: Text(l10n.save),
          ),
        ],
      ),
      body: _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(l10n.genericError(_error!))))
          : renew == null && _members == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    Text(l10n.competencyValidateHint),
                    const SizedBox(height: InstriqSpacing.lg),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.event_outlined),
                      label: Text(_validUntil == null
                          ? l10n.competencyNoExpiry
                          : l10n.competencyValidUntil(
                              MaterialLocalizations.of(context).formatShortDate(_validUntil!))),
                      onPressed: _pickDate,
                    ),
                    const SizedBox(height: InstriqSpacing.lg),
                    if (renew != null) ...[
                      Text(renew.displayName, style: Theme.of(context).textTheme.titleMedium),
                      Text(renew.title),
                    ] else ...[
                      Text(l10n.readingReportPerson, style: labels),
                      const SizedBox(height: InstriqSpacing.sm),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final m in _members!)
                            ChoiceChip(
                              label: Text(m.displayName ?? '—'),
                              selected: _userId == m.id,
                              onSelected: (v) => setState(() => _userId = v ? m.id : null),
                            ),
                        ],
                      ),
                      const SizedBox(height: InstriqSpacing.lg),
                      Text(l10n.competencyWhat, style: labels),
                      TextField(
                        onChanged: (v) => setState(() => _filter = v),
                        decoration: const InputDecoration(prefixIcon: Icon(Icons.search), isDense: true),
                      ),
                      RadioGroup<String>(
                        groupValue: _refKey,
                        onChanged: (v) => setState(() => _refKey = v),
                        child: Column(
                          children: [
                            for (final c in _content)
                              if (filter.isEmpty || c.title.toLowerCase().contains(filter))
                                RadioListTile<String>(
                                  value: c.key,
                                  title: Text(c.title.isEmpty ? '—' : c.title),
                                  contentPadding: EdgeInsets.zero,
                                ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
    );
  }
}
