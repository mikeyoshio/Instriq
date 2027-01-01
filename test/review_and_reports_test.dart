import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instriq/l10n/app_localizations.dart';
import 'package:instriq/models/audit_entry.dart';
import 'package:instriq/models/group_document.dart';
import 'package:instriq/models/instrument_incident.dart';
import 'package:instriq/models/reading.dart';
import 'package:instriq/services/pdf_export.dart';
import 'package:instriq/widgets/document_review_panel.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
// ignore: implementation_imports
import 'package:printing/src/interface.dart';

/// Genera el PDF de verdad en vez de abrir el diálogo de imprimir.
class _FakePrinting extends PrintingPlatform {
  Uint8List? bytes;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  Future<bool> layoutPdf(
    Printer? printer,
    LayoutCallback onLayout,
    String name,
    PdfPageFormat format,
    bool dynamicLayout,
    bool usePrinterSettings,
    OutputType outputType,
    bool forceCustomPrintPaper,
  ) async {
    bytes = await onLayout(format);
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final l10n = lookupAppLocalizations(const Locale('ca'));
  late _FakePrinting printing;
  setUp(() => PrintingPlatform.instance = printing = _FakePrinting());

  /// Con PDF_OUT=carpeta se guardan para mirarlos.
  void keep(String name) {
    final bytes = printing.bytes!;
    expect(String.fromCharCodes(bytes.take(4)), '%PDF');
    final out = Platform.environment['PDF_OUT'];
    if (out != null) File('$out/$name.pdf').writeAsBytesSync(bytes);
  }

  test('la revisión caduca al día siguiente de su fecha', () {
    final due = DateTime(2027, 2, 16);
    expect(isReviewOverdue(due, DateTime(2027, 2, 16, 23, 59)), isFalse);
    expect(isReviewOverdue(due, DateTime(2027, 2, 17)), isTrue);
  });

  test('un documento sin las columnas de v81, o guardado sin conexión, se lee igual', () {
    final row = {'id': 'a', 'kind': 'protocol', 'workspace_id': 'w'};
    expect(GroupDocument.fromRow(row).nextReviewOn, isNull);
    final d = GroupDocument.fromRow({...row, 'review_interval_months': 12, 'next_review_on': '2027-02-16'});
    final again = GroupDocument.fromRow(d.toCacheRow());
    expect(again.nextReviewOn, DateTime(2027, 2, 16));
    expect(again.reviewIntervalMonths, 12);
  });

  test('informe de incidencias: muchas, y una con un texto de más de una página', () async {
    await exportIncidentReportPdf(
      organizationName: 'Hospital Demo — Instriq',
      incidents: [
        for (var i = 0; i < 40; i++)
          InstrumentIncident(
            instrumentRefType: 'catalog',
            instrumentRefId: 'pinza-kelly',
            organizationId: 'o',
            severity: IncidentSeverity.values[i % 3],
            status: IncidentStatus.values[i % 3],
            description: i == 1 ? 'La cremallera no tanca… ' * 400 : 'La cremallera no tanca “bé” — cost: 40 €',
            rootCause: i % 3 == 0 ? null : 'Desgast',
            correctiveAction: i % 3 == 0 ? null : 'Substituïda i revisada la resta de la caixa',
            resolvedBy: 'p1',
            resolvedAt: i % 3 == 0 ? null : DateTime(2027, 1, 10),
            verifiedBy: 'p2',
            verifiedAt: i % 3 == 2 ? DateTime(2027, 1, 12) : null,
            createdAt: DateTime(2027, 1, 5),
          ),
      ],
      instrumentNames: {'pinza-kelly': 'Pinça Kelly'},
      workspaceNames: const {},
      memberNames: {'p1': 'Núria Roca'},
      l10n: l10n,
    );
    keep('incidencies');
  });

  test('informe de lecturas de un equipo grande: más de una página', () async {
    await exportReadingReportPdf(
      title: 'Recompte',
      versionNumber: 2,
      rows: [
        for (var i = 0; i < 120; i++)
          ReadingStatusRow.fromRow({'user_id': '$i', 'display_name': 'Persona $i', 'state': 'pending'}),
      ],
      l10n: l10n,
    );
    keep('lectures');
  });

  test('registro de auditoría en PDF', () async {
    await exportAuditLogPdf(
      entries: [
        for (var i = 0; i < 200; i++)
          AuditEntry.fromRow({
            'id': '$i',
            'action': i.isEven ? 'document_reviewed' : 'second_approver_changed',
            'entity_type': 'group_document',
            'metadata': {'title': 'Recompte', 'enabled': true},
            'created_at': '2027-01-05T10:00:00Z',
          }),
      ],
      l10n: l10n,
    );
    keep('auditoria');
  });

  Future<void> pumpPanel(WidgetTester tester, {DateTime? next, required bool canReview}) => tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ca'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: DocumentReviewPanel(
              document: GroupDocument(
                id: 'a',
                kind: DocumentKind.protocol,
                workspaceId: 'w',
                nextReviewOn: next,
                reviewIntervalMonths: next == null ? null : 12,
              ),
              canReview: canReview,
              onChanged: () async {},
            ),
          ),
        ),
      );

  testWidgets('quien solo lee ve la fecha pero no los botones', (tester) async {
    await pumpPanel(tester, next: DateTime(2020), canReview: false);
    expect(find.textContaining('Revisió caducada'), findsOneWidget);
    expect(find.byType(TextButton), findsNothing);
    await pumpPanel(tester, canReview: false);
    expect(find.byType(Text), findsNothing);
  });

  testWidgets('quien aprueba puede renovarla y cambiar el plazo', (tester) async {
    await pumpPanel(tester, next: DateTime(2100), canReview: true);
    expect(find.textContaining('Revisar abans del'), findsOneWidget);
    await tester.tap(find.text(l10n.reviewStillValidAction));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text(l10n.cancel));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.reviewChangeAction));
    await tester.pumpAndSettle();
    expect(find.text(l10n.reviewEveryMonths(24)), findsOneWidget);
    expect(find.text(l10n.reviewNone), findsOneWidget);
  });
}
