import 'package:flutter/material.dart';

import '../design_system/tokens.dart';
import '../l10n/app_localizations.dart';
import '../models/reading.dart';

/// Qui llegeix respon les preguntes abans de confirmar (schema_v82). Les
/// corregeix el servidor: l'app no sap mai quina és la correcta. Retorna true
/// si la lectura ha quedat confirmada.
class ReadingQuizScreen extends StatefulWidget {
  final List<ReadingQuestion> questions;

  /// Llença [ReadingQuizWrong] si n'hi ha d'incorrectes.
  final Future<void> Function(List<int> answers) onSubmit;

  const ReadingQuizScreen({super.key, required this.questions, required this.onSubmit});

  @override
  State<ReadingQuizScreen> createState() => _ReadingQuizScreenState();
}

class _ReadingQuizScreenState extends State<ReadingQuizScreen> {
  /// Qui escriu les preguntes sol posar la bona sempre al mateix lloc.
  late final _order = [
    for (final q in widget.questions) List.generate(q.options.length, (i) => i)..shuffle(),
  ];
  late final _answers = List<int?>.filled(widget.questions.length, null);
  Set<int> _wrong = const {};
  bool _sending = false;

  Future<void> _submit() async {
    final l10n = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    setState(() => _sending = true);
    try {
      await widget.onSubmit([for (final a in _answers) a!]);
      navigator.pop(true);
      return;
    } on ReadingQuizWrong catch (e) {
      if (mounted) setState(() => _wrong = e.questions);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.saveError(e.toString()))));
    }
    if (mounted) setState(() => _sending = false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.readingQuestionsTitle)),
      body: ListView(
        padding: const EdgeInsets.all(InstriqSpacing.lg),
        children: [
          Text(l10n.readingQuizIntro),
          const SizedBox(height: InstriqSpacing.lg),
          for (final (i, q) in widget.questions.indexed)
            Card(
              margin: const EdgeInsets.only(bottom: InstriqSpacing.md),
              child: Padding(
                padding: const EdgeInsets.all(InstriqSpacing.md),
                child: RadioGroup<int>(
                  groupValue: _answers[i],
                  onChanged: (v) => setState(() {
                    _answers[i] = v;
                    _wrong = {..._wrong}..remove(i);
                  }),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('${i + 1}. ${q.question}', style: theme.textTheme.titleSmall),
                      for (final o in _order[i])
                        RadioListTile<int>(value: o, title: Text(q.options[o]), contentPadding: EdgeInsets.zero),
                      if (_wrong.contains(i))
                        Semantics(
                          liveRegion: true,
                          child: Row(
                            children: [
                              Icon(Icons.error_outline, size: 18, color: theme.colorScheme.error),
                              const SizedBox(width: InstriqSpacing.sm),
                              Expanded(
                                child: Text(l10n.readingQuizWrong, style: TextStyle(color: theme.colorScheme.error)),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          if (_wrong.isNotEmpty)
            TextButton.icon(
              icon: const Icon(Icons.menu_book_outlined),
              label: Text(l10n.readingQuizReadAgain),
              onPressed: () => Navigator.of(context).pop(false),
            ),
          FilledButton.icon(
            icon: const Icon(Icons.task_alt),
            label: Text(l10n.readingConfirmAction),
            onPressed: _sending || _wrong.isNotEmpty || _answers.contains(null) ? null : _submit,
          ),
        ],
      ),
    );
  }
}
