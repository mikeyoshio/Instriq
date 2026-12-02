import 'package:flutter/material.dart';

import '../design_system/components/instriq_list_item.dart';
import '../design_system/components/instriq_section_header.dart';
import '../design_system/tokens.dart';
import '../l10n/app_localizations.dart';
import '../models/hospital.dart';
import '../models/reading.dart';
import '../services/profile_service.dart';
import '../services/reading_service.dart';
import '../widgets/reading_panel.dart';

IconData _iconFor(String refType) => switch (refType) {
      'tray' => Icons.inventory_2_outlined,
      'preference_card' => Icons.assignment_ind_outlined,
      _ => Icons.description_outlined,
    };

/// Plans d'acollida (schema_v77): llistes de tècniques/protocols, safates i
/// targetes que la supervisió assigna a una persona nova. Cada element entra
/// a "Pendent de llegir" d'aquella persona.
class OnboardingPlansScreen extends StatefulWidget {
  const OnboardingPlansScreen({super.key});

  @override
  State<OnboardingPlansScreen> createState() => _OnboardingPlansScreenState();
}

class _OnboardingPlansScreenState extends State<OnboardingPlansScreen> {
  List<OnboardingPlan>? _plans;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final plans = await ReadingService.instance.fetchPlans();
      if (mounted) setState(() => _plans = plans);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _open(Widget screen) async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final plans = _plans;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.onboardingPlansTitle)),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _open(const OnboardingPlanEditScreen()),
        icon: const Icon(Icons.add),
        label: Text(l10n.onboardingPlanNew),
      ),
      body: _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(l10n.saveError(_error!))))
          : plans == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 96),
                  children: [
                    Text(l10n.onboardingPlansIntro),
                    const SizedBox(height: InstriqSpacing.lg),
                    if (plans.isEmpty) Text(l10n.onboardingPlansEmpty),
                    for (final p in plans) ...[
                      InstriqListItem(
                        icon: Icons.route_outlined,
                        title: p.name,
                        subtitle: l10n.onboardingPlanItemCount(p.items.length),
                        onTap: () => _open(OnboardingPlanDetailScreen(plan: p)),
                      ),
                      const SizedBox(height: InstriqSpacing.sm),
                    ],
                  ],
                ),
    );
  }
}

class OnboardingPlanDetailScreen extends StatefulWidget {
  final OnboardingPlan plan;

  const OnboardingPlanDetailScreen({super.key, required this.plan});

  @override
  State<OnboardingPlanDetailScreen> createState() => _OnboardingPlanDetailScreenState();
}

class _OnboardingPlanDetailScreenState extends State<OnboardingPlanDetailScreen> {
  late OnboardingPlan _plan = widget.plan;
  Map<String, String> _titles = {};
  List<OnboardingProgressRow>? _progress;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final results = await Future.wait([
        ReadingService.instance.fetchPickableContent(),
        ReadingService.instance.fetchPlanProgress(_plan.id),
        ReadingService.instance.fetchPlans(),
      ]);
      if (!mounted) return;
      final plans = results[2] as List<OnboardingPlan>;
      setState(() {
        _titles = {for (final r in results[0] as List<ReadingRef>) r.key: r.title};
        _progress = results[1] as List<OnboardingProgressRow>;
        _plan = plans.firstWhere((p) => p.id == _plan.id, orElse: () => _plan);
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AppLocalizations.of(context)!.saveError('$e'))));
      }
    }
  }

  Future<void> _assign() async {
    final l10n = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.of(context);
    List<HospitalMember> members;
    try {
      members = await ProfileService.instance.fetchMembers();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.saveError('$e'))));
      return;
    }
    if (!mounted) return;
    String? userId;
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
                Text(l10n.onboardingPlanAssign, style: Theme.of(ctx).textTheme.titleLarge),
                const SizedBox(height: InstriqSpacing.lg),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final m in members)
                      ChoiceChip(
                        label: Text(m.displayName ?? '—'),
                        selected: userId == m.id,
                        onSelected: (v) => setSheet(() => userId = v ? m.id : null),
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
                      initialDate: due ?? now.add(const Duration(days: 30)),
                    );
                    setSheet(() => due = picked);
                  },
                ),
                const SizedBox(height: InstriqSpacing.lg),
                FilledButton(
                  onPressed: userId == null ? null : () => Navigator.pop(ctx, true),
                  child: Text(l10n.readingAssignConfirm),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (ok != true || userId == null) return;
    try {
      await ReadingService.instance.assignPlan(_plan.id, userId!, due);
      messenger.showSnackBar(SnackBar(content: Text(l10n.onboardingPlanAssignedSnackbar)));
      _load();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.saveError('$e'))));
    }
  }

  Future<void> _unassign(OnboardingProgressRow row) async {
    final l10n = AppLocalizations.of(context)!;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(l10n.onboardingPlanUnassignConfirm(row.displayName)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(l10n.cancel)),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l10n.onboardingPlanUnassign)),
        ],
      ),
    );
    if (ok != true) return;
    await ReadingService.instance.unassignPlan(_plan.id, row.userId);
    _load();
  }

  Future<void> _delete() async {
    final l10n = AppLocalizations.of(context)!;
    final navigator = Navigator.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(l10n.onboardingPlanDeleteConfirm),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(l10n.cancel)),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l10n.deleteTooltip)),
        ],
      ),
    );
    if (ok != true) return;
    await ReadingService.instance.deletePlan(_plan.id);
    navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final dates = MaterialLocalizations.of(context);
    final progress = _progress;
    return Scaffold(
      appBar: AppBar(
        title: Text(_plan.name),
        actions: [
          IconButton(
            icon: const Icon(Icons.edit),
            tooltip: l10n.editTooltip,
            onPressed: () async {
              await Navigator.of(context)
                  .push(MaterialPageRoute(builder: (_) => OnboardingPlanEditScreen(plan: _plan)));
              _load();
            },
          ),
          IconButton(icon: const Icon(Icons.delete_outline), tooltip: l10n.deleteTooltip, onPressed: _delete),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _assign,
        icon: const Icon(Icons.person_add_alt_1_outlined),
        label: Text(l10n.onboardingPlanAssign),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 96),
        children: [
          InstriqSectionHeader(l10n.onboardingPlanPeople),
          const SizedBox(height: InstriqSpacing.md),
          if (progress == null)
            const Center(child: CircularProgressIndicator())
          else if (progress.isEmpty)
            Text(l10n.onboardingPlanNobody)
          else
            for (final row in progress) ...[
              InstriqListItem(
                icon: row.done >= row.total && row.total > 0 ? Icons.task_alt : Icons.hourglass_bottom,
                title: row.displayName.isEmpty ? '—' : row.displayName,
                subtitle: [
                  l10n.onboardingPlanProgress(row.done, row.total),
                  if (row.dueDate != null) l10n.readingDueBy(dates.formatShortDate(row.dueDate!)),
                ].join(' · '),
                trailing: IconButton(
                  icon: const Icon(Icons.close),
                  tooltip: l10n.onboardingPlanUnassign,
                  onPressed: () => _unassign(row),
                ),
              ),
              const SizedBox(height: InstriqSpacing.sm),
            ],
          const SizedBox(height: InstriqSpacing.lg),
          InstriqSectionHeader(l10n.onboardingPlanContents),
          const SizedBox(height: InstriqSpacing.md),
          for (final item in _plan.items) ...[
            InstriqListItem(
              icon: _iconFor(item.refType),
              title: _titles[item.key] ?? '…',
              onTap: () => openReadingRef(context, item.refType, item.refId),
            ),
            const SizedBox(height: InstriqSpacing.sm),
          ],
        ],
      ),
    );
  }
}

class OnboardingPlanEditScreen extends StatefulWidget {
  final OnboardingPlan? plan;

  const OnboardingPlanEditScreen({super.key, this.plan});

  @override
  State<OnboardingPlanEditScreen> createState() => _OnboardingPlanEditScreenState();
}

class _OnboardingPlanEditScreenState extends State<OnboardingPlanEditScreen> {
  late final _name = TextEditingController(text: widget.plan?.name ?? '');
  late final List<String> _selected = [for (final i in widget.plan?.items ?? const <ReadingRef>[]) i.key];
  List<ReadingRef>? _content;
  String _filter = '';
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    ReadingService.instance.fetchPickableContent().then((c) {
      if (mounted) setState(() => _content = c);
    }).catchError((_) {
      if (mounted) setState(() => _content = const []);
    });
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context)!;
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final byKey = {for (final c in _content ?? const <ReadingRef>[]) c.key: c};
    setState(() => _saving = true);
    try {
      await ReadingService.instance.savePlan(
        id: widget.plan?.id,
        name: _name.text.trim(),
        items: [for (final k in _selected) if (byKey[k] != null) byKey[k]!],
      );
      navigator.pop();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.saveError('$e'))));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final content = _content;
    final f = _filter.toLowerCase();
    final visible = content?.where((c) => f.isEmpty || c.title.toLowerCase().contains(f)).toList();
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.plan == null ? l10n.onboardingPlanNew : l10n.editTooltip),
        actions: [
          TextButton(
            onPressed: _saving || _name.text.trim().isEmpty || _selected.isEmpty ? null : _save,
            child: Text(l10n.onboardingPlanSave),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          TextField(
            controller: _name,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(labelText: l10n.onboardingPlanName, hintText: l10n.onboardingPlanNameHint),
          ),
          const SizedBox(height: InstriqSpacing.lg),
          Text(l10n.onboardingPlanPick(_selected.length), style: Theme.of(context).textTheme.labelLarge),
          const SizedBox(height: InstriqSpacing.sm),
          TextField(
            onChanged: (v) => setState(() => _filter = v),
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search), isDense: true),
          ),
          const SizedBox(height: InstriqSpacing.sm),
          if (visible == null)
            const Center(child: CircularProgressIndicator())
          else
            for (final c in visible)
              CheckboxListTile(
                value: _selected.contains(c.key),
                onChanged: (v) => setState(() => v == true ? _selected.add(c.key) : _selected.remove(c.key)),
                secondary: Icon(_iconFor(c.refType)),
                title: Text(c.title.isEmpty ? '—' : c.title),
                controlAffinity: ListTileControlAffinity.trailing,
                contentPadding: EdgeInsets.zero,
              ),
        ],
      ),
    );
  }
}
