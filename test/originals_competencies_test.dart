import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:instriq/l10n/app_localizations.dart';
import 'package:instriq/models/competency.dart';
import 'package:instriq/models/group_document_version.dart';
import 'package:instriq/navigation/router.dart';
import 'package:instriq/screens/group_document_diff_screen.dart';
import 'package:instriq/services/pdf_export.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
// ignore: implementation_imports
import 'package:printing/src/interface.dart';

class _FakePrinting extends PrintingPlatform {
  Uint8List? bytes;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  Future<bool> layoutPdf(Printer? printer, LayoutCallback onLayout, String name, PdfPageFormat format,
      bool dynamicLayout, bool usePrinterSettings, OutputType outputType, bool forceCustomPrintPaper) async {
    bytes = await onLayout(format);
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final l10n = lookupAppLocalizations(const Locale('ca'));
  late _FakePrinting printing;
  setUp(() => PrintingPlatform.instance = printing = _FakePrinting());

  void keep(String name) {
    expect(String.fromCharCodes(printing.bytes!.take(4)), '%PDF');
    final out = Platform.environment['PDF_OUT'];
    if (out != null) File('$out/$name.pdf').writeAsBytesSync(printing.bytes!);
  }

  const id = '11111111-1111-4111-8111-111111111111';

  test('el que porta el QR imprès és una ruta que existeix', () {
    final location = Uri.parse(trayQrUrl(id)).fragment;
    final router = buildRouter(GlobalKey<NavigatorState>());
    addTearDown(router.dispose);
    final direct = router.configuration.findMatch(Uri.parse(location));
    expect(direct.isError, isFalse);
    final target = router.configuration.findMatch(Uri.parse('/inicio$location'));
    expect(target.isError, isFalse);
    expect(target.pathParameters['id'], id);
    expect(direct.matches.first.route, isA<GoRoute>());
  });

  test('etiquetes QR: més d\'una pàgina i noms llargs', () async {
    await exportTrayLabelsPdf(
      workspaceName: 'Quiròfan 3',
      trays: [
        (id: id, name: 'Laparoscòpia bàsica'),
        for (var i = 0; i < 15; i++)
          (id: '${id.substring(0, 34)}${10 + i}', name: 'Safata de traumatologia amb un nom molt i molt llarg número $i per veure què passa'),
      ],
    );
    keep('etiquetes');
  });

  test('registre de competències en PDF', () async {
    await exportCompetenciesPdf(
      personName: 'Infermera Demo',
      organizationName: 'Hospital Demo',
      l10n: l10n,
      items: [
        Competency.fromRow({
          'id': '1', 'user_id': 'u', 'display_name': 'Infermera Demo', 'ref_type': 'group_document', 'ref_id': id,
          'title': 'Recompte de gases', 'version_number': 2, 'validated_by_name': 'Supervisora Demo',
          'validated_at': '2027-01-10T10:00:00Z', 'valid_until': '2029-01-10', 'state': 'ok', 'can_manage': true,
        }),
        Competency.fromRow({
          'id': '2', 'user_id': 'u', 'display_name': 'Infermera Demo', 'ref_type': 'tray', 'ref_id': id,
          'title': 'Laparoscòpia', 'version_number': 1, 'validated_by_name': null,
          'validated_at': '2026-01-10T10:00:00Z', 'valid_until': null, 'state': 'outdated',
        }),
      ],
    );
    keep('competencies');
  });

  testWidgets('qui aprova veu el contingut d\'un document nou, també consumibles i posició', (tester) async {
    // Finestra alta: la llista només construeix el que es veu.
    tester.view.physicalSize = const Size(1200, 6000);
    addTearDown(tester.view.reset);
    const empty = GroupDocumentVersion(
        id: '', documentId: 'd', versionNumber: 0, status: GroupDocumentVersionStatus.inReview, title: '');
    const first = GroupDocumentVersion(
      id: 'v', documentId: 'd', versionNumber: 1, status: GroupDocumentVersionStatus.inReview, title: 'Recompte',
      patientPositioning: 'Supí', consumables: [ConsumableItem(name: 'Gases', quantity: '10')],
    );
    await tester.pumpWidget(const MaterialApp(
      locale: Locale('ca'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupDocumentDiffScreen(oldVersion: empty, newVersion: first),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('Supí'), findsOneWidget);
    expect(find.textContaining('Gases · 10'), findsOneWidget);

    // Mateix consumible amb una altra quantitat: «modificat», no alta i baixa.
    const second = GroupDocumentVersion(
      id: 'v2', documentId: 'd', versionNumber: 2, status: GroupDocumentVersionStatus.inReview, title: 'Recompte',
      patientPositioning: 'Supí', consumables: [ConsumableItem(name: 'Gases', quantity: '20')],
    );
    await tester.pumpWidget(const MaterialApp(
      locale: Locale('ca'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupDocumentDiffScreen(oldVersion: first, newVersion: second),
    ));
    await tester.pumpAndSettle();
    expect(find.text(l10n.modifiedChangeLabel('Gases · 20')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
