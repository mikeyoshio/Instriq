import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instriq/l10n/app_localizations.dart';
import 'package:instriq/models/reading.dart';
import 'package:instriq/screens/reading_quiz_screen.dart';

void main() {
  final l10n = lookupAppLocalizations(const Locale('ca'));

  test('les incorrectes del servidor compten des d\'1', () {
    expect(ReadingQuizWrong.fromDetail('1,3').questions, {0, 2});
    expect(ReadingQuizWrong.fromDetail(null).questions, isEmpty);
  });

  testWidgets('cal respondre-ho tot, i una incorrecta es pot corregir', (tester) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final sent = <List<int>>[];
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('ca'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ReadingQuizScreen(
        questions: const [
          ReadingQuestion(question: 'Qui compta?', options: ['Ningú', 'Dues persones']),
          ReadingQuestion(question: 'Quan?', options: ['Abans', 'Mai']),
        ],
        onSubmit: (a) async {
          sent.add(a);
          if (a[0] != 1) throw const ReadingQuizWrong({0});
        },
      ),
    ));
    final confirm = find.widgetWithText(FilledButton, l10n.readingConfirmAction);
    bool enabled() => tester.widget<FilledButton>(confirm).onPressed != null;

    await tester.tap(find.text('Ningú'));
    await tester.pump();
    expect(enabled(), isFalse, reason: 'falta la segona');
    await tester.tap(find.text('Abans'));
    await tester.pump();
    await tester.tap(confirm);
    await tester.pump();
    expect(find.text(l10n.readingQuizWrong), findsOneWidget);
    expect(enabled(), isFalse, reason: 'cal canviar la incorrecta');

    await tester.tap(find.text('Dues persones'));
    await tester.pump();
    expect(find.text(l10n.readingQuizWrong), findsNothing);
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    // Els índexs són els del servidor, encara que es mostrin barrejats.
    expect(sent, [[0, 0], [1, 0]]);
  });
}
