import 'package:flutter/material.dart';

import '../design_system/tokens.dart';
import '../l10n/app_localizations.dart';
import '../models/reading.dart';
import '../services/reading_service.dart';

const _maxQuestions = 5;
const _maxOptions = 4;

class _Draft {
  final TextEditingController question;
  final List<TextEditingController> options;
  int correct;

  _Draft(ReadingQuestion? q)
      : question = TextEditingController(text: q?.question),
        options = [
          for (final o in q?.options ?? const ['', '', '']) TextEditingController(text: o),
        ],
        correct = q?.correct ?? 0;

  ReadingQuestion toQuestion() => ReadingQuestion(
        question: question.text.trim(),
        options: [for (final o in options) o.text.trim()],
        correct: correct,
      );

  void dispose() {
    question.dispose();
    for (final o in options) {
      o.dispose();
    }
  }
}

/// Qui aprova escriu les preguntes de comprensió d'un contingut
/// (schema_v82). Retorna true si s'han desat.
class ReadingQuestionsScreen extends StatefulWidget {
  final String refType;
  final String refId;

  const ReadingQuestionsScreen({super.key, required this.refType, required this.refId});

  @override
  State<ReadingQuestionsScreen> createState() => _ReadingQuestionsScreenState();
}

class _ReadingQuestionsScreenState extends State<ReadingQuestionsScreen> {
  final _form = GlobalKey<FormState>();
  List<_Draft>? _drafts;
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final d in _drafts ?? const <_Draft>[]) {
      d.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final qs = await ReadingService.instance.fetchQuestionsForEdit(widget.refType, widget.refId);
      if (mounted) setState(() => _drafts = [for (final q in qs) _Draft(q)]);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final l10n = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    setState(() => _saving = true);
    try {
      await ReadingService.instance
          .saveQuestions(widget.refType, widget.refId, [for (final d in _drafts!) d.toQuestion()]);
      messenger.showSnackBar(SnackBar(content: Text(l10n.readingQuestionsSaved)));
      navigator.pop(true);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.saveError(e.toString()))));
      if (mounted) setState(() => _saving = false);
    }
  }

  /// El camp que es treu encara és a l'arbre fins al proper fotograma.
  void _disposeLater(VoidCallback dispose) => WidgetsBinding.instance.addPostFrameCallback((_) => dispose());

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final drafts = _drafts;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.readingQuestionsTitle),
        actions: [
          TextButton(onPressed: drafts == null || _saving ? null : _save, child: Text(l10n.save)),
        ],
      ),
      body: _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(l10n.saveError(_error!))))
          : drafts == null
              ? const Center(child: CircularProgressIndicator())
              : Form(
                  key: _form,
                  // No és una llista mandrosa: cal validar també el que no es veu.
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(InstriqSpacing.lg),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(l10n.readingQuestionsHint),
                        const SizedBox(height: InstriqSpacing.lg),
                        for (final (i, d) in drafts.indexed) _questionCard(l10n, i, d),
                        if (drafts.length < _maxQuestions)
                          OutlinedButton.icon(
                            icon: const Icon(Icons.add),
                            label: Text(l10n.readingQuestionAdd),
                            onPressed: () => setState(() => drafts.add(_Draft(null))),
                          ),
                      ],
                    ),
                  ),
                ),
    );
  }

  Widget _questionCard(AppLocalizations l10n, int i, _Draft d) {
    String? required(String? v) => (v ?? '').trim().isEmpty ? l10n.readingQuestionRequired : null;
    return Card(
      key: ObjectKey(d),
      margin: const EdgeInsets.only(bottom: InstriqSpacing.md),
      child: Padding(
        padding: const EdgeInsets.all(InstriqSpacing.md),
        child: RadioGroup<int>(
          groupValue: d.correct,
          onChanged: (v) => setState(() => d.correct = v ?? 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(l10n.readingQuestionNumber(i + 1), style: Theme.of(context).textTheme.titleSmall),
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline),
                    tooltip: l10n.remove,
                    onPressed: () {
                      setState(() => _drafts!.removeAt(i));
                      _disposeLater(d.dispose);
                    },
                  ),
                ],
              ),
              TextFormField(
                controller: d.question,
                maxLength: 300,
                maxLines: null,
                decoration: InputDecoration(labelText: l10n.readingQuestionLabel),
                validator: required,
              ),
              Text(l10n.readingQuestionMarkCorrect, style: Theme.of(context).textTheme.bodySmall),
              for (final (j, o) in d.options.indexed)
                Row(
                  key: ObjectKey(o),
                  children: [
                    Semantics(label: l10n.readingQuestionMarkCorrect, child: Radio<int>(value: j)),
                    Expanded(
                      child: TextFormField(
                        controller: o,
                        maxLength: 200,
                        decoration: InputDecoration(labelText: l10n.readingAnswerNumber(j + 1), counterText: ''),
                        validator: required,
                      ),
                    ),
                    if (d.options.length > 2)
                      IconButton(
                        icon: const Icon(Icons.close),
                        tooltip: l10n.remove,
                        onPressed: () {
                          setState(() {
                            d.options.removeAt(j);
                            if (d.correct == j) {
                              d.correct = 0;
                            } else if (d.correct > j) {
                              d.correct--;
                            }
                          });
                          _disposeLater(o.dispose);
                        },
                      ),
                  ],
                ),
              if (d.options.length < _maxOptions)
                TextButton.icon(
                  icon: const Icon(Icons.add),
                  label: Text(l10n.readingAnswerAdd),
                  onPressed: () => setState(() => d.options.add(TextEditingController())),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
