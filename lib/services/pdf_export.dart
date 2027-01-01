import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../l10n/app_localizations.dart';
import '../models/audit_entry.dart';
import '../models/competency.dart';
import '../models/custom_instrument.dart';
import '../models/group_document_version.dart';
import '../models/instrument_incident.dart';
import '../models/preference_card.dart';
import '../models/tray.dart';
import '../models/reading.dart';
import 'supabase_config.dart';
import '../utils/audit_label.dart';
import '../widgets/instrument_incident_label.dart';

/// Genera el PDF del checklist de una bandeja publicada y lo manda al
/// diálogo nativo de imprimir/guardar de la plataforma (incluido el diálogo
/// de impresión del navegador en Flutter Web) -- pensado como respaldo en
/// papel puntual para el caso concreto del día, no como sustituto de la app.
Future<void> exportTrayChecklistPdf({
  required TrayVersion published,
  required List<CustomInstrument> customInstruments,
  required String? specialtyLabel,
  required AppLocalizations l10n,
  required String languageCode,
}) async {
  final hasPositions = published.items.any((i) => (i.position ?? '').trim().isNotEmpty);

  final table = pw.Table(
    border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
    columnWidths: hasPositions
        ? {0: const pw.FlexColumnWidth(2), 1: const pw.FlexColumnWidth(4), 2: const pw.FlexColumnWidth(1)}
        : {0: const pw.FlexColumnWidth(5), 1: const pw.FlexColumnWidth(1)},
    children: [
      pw.TableRow(
        decoration: const pw.BoxDecoration(color: PdfColors.grey200),
        children: [
          if (hasPositions) _cell(l10n.pdfPositionColumn, bold: true),
          _cell(l10n.pdfInstrumentColumn, bold: true),
          _cell(l10n.pdfQuantityColumn, bold: true, alignment: pw.Alignment.centerRight),
        ],
      ),
      for (final item in published.items)
        pw.TableRow(
          children: [
            if (hasPositions) _cell(item.position ?? ''),
            _cell(item.resolveName(customInstruments, languageCode: languageCode)),
            _cell('${item.expectedQty}', alignment: pw.Alignment.centerRight),
          ],
        ),
    ],
  );

  await _layoutAndPrint(
    title: published.name,
    specialtyLabel: specialtyLabel,
    versionNumber: published.versionNumber,
    l10n: l10n,
    body: [table],
    observations: published.observations,
  );
}

/// Igual que [exportTrayChecklistPdf] pero para una técnica/protocolo: la
/// tabla de arriba (instrumental con cantidad) no tiene sentido aquí, así
/// que el cuerpo es la lista de pasos (agrupados por categoría si los hay,
/// al estilo checklist de seguridad quirúrgica de la OMS que ya usa
/// [ProtocolStep.category]) más el material fungible si se registró alguno.
Future<void> exportGroupDocumentPdf({
  required GroupDocumentVersion published,
  required String? specialtyLabel,
  required AppLocalizations l10n,
}) async {
  final stepsByCategory = <String, List<ProtocolStep>>{};
  for (final step in published.steps) {
    stepsByCategory.putIfAbsent(step.category ?? '', () => []).add(step);
  }

  final body = pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: [
      for (final entry in stepsByCategory.entries) ...[
        if (entry.key.isNotEmpty) ...[
          pw.SizedBox(height: 10),
          pw.Text(entry.key, style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 4),
        ],
        for (var i = 0; i < entry.value.length; i++)
          pw.Padding(
            padding: const pw.EdgeInsets.only(bottom: 6),
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Container(
                  width: 18,
                  height: 18,
                  alignment: pw.Alignment.center,
                  decoration: pw.BoxDecoration(shape: pw.BoxShape.circle, border: pw.Border.all(width: 0.75)),
                  child: pw.Text('${i + 1}', style: const pw.TextStyle(fontSize: 9)),
                ),
                pw.SizedBox(width: 8),
                pw.Expanded(child: pw.Text(entry.value[i].text, style: const pw.TextStyle(fontSize: 10))),
              ],
            ),
          ),
      ],
      if (published.consumables.isNotEmpty) ...[
        pw.SizedBox(height: 14),
        pw.Text(l10n.pdfConsumablesLabel, style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 4),
        for (final c in published.consumables)
          pw.Text(
            '•  ${c.name}${(c.quantity ?? '').trim().isNotEmpty ? ' (${c.quantity})' : ''}',
            style: const pw.TextStyle(fontSize: 10),
          ),
      ],
    ],
  );

  await _layoutAndPrint(
    title: published.title,
    specialtyLabel: specialtyLabel,
    versionNumber: published.versionNumber,
    l10n: l10n,
    body: [body],
    observations: null,
  );
}

/// Igual que [exportTrayChecklistPdf], para una tarjeta de preferencia: el
/// título es cirujano + procedimiento (no hay "nombre" propio de la tarjeta)
/// y cada ítem lleva una nota libre en vez de cantidad.
Future<void> exportPreferenceCardPdf({
  required PreferenceCardVersion published,
  required String surgeonName,
  required AppLocalizations l10n,
}) async {
  final hasNotes = published.items.any((i) => (i.note ?? '').trim().isNotEmpty);

  final table = pw.Table(
    border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
    columnWidths: hasNotes
        ? {0: const pw.FlexColumnWidth(3), 1: const pw.FlexColumnWidth(3)}
        : {0: const pw.FlexColumnWidth(1)},
    children: [
      pw.TableRow(
        decoration: const pw.BoxDecoration(color: PdfColors.grey200),
        children: [
          _cell(l10n.pdfInstrumentColumn, bold: true),
          if (hasNotes) _cell(l10n.pdfObservationsLabel, bold: true),
        ],
      ),
      for (final item in published.items)
        pw.TableRow(
          children: [
            _cell(item.customName),
            if (hasNotes) _cell(item.note ?? ''),
          ],
        ),
    ],
  );

  final title = surgeonName.trim().isEmpty ? published.procedureName : '$surgeonName — ${published.procedureName}';

  await _layoutAndPrint(
    title: title,
    specialtyLabel: null,
    versionNumber: published.versionNumber,
    l10n: l10n,
    body: [table],
    observations: published.generalNotes,
  );
}

Future<void> _layoutAndPrint({
  required String title,
  required String? specialtyLabel,
  int? versionNumber,
  required AppLocalizations l10n,
  // Una lista, no una columna: una tabla dentro de una columna no puede pasar
  // de página y el PDF entero falla.
  required List<pw.Widget> body,
  required String? observations,
}) async {
  // Helvetica (la fuente por defecto del PDF) no tiene «—», «€» ni comillas
  // tipográficas: esos caracteres salen de Inter.
  final inter = pw.Font.ttf(await rootBundle.load('assets/fonts/Inter.ttf'));
  final doc = pw.Document(theme: pw.ThemeData.withFont(fontFallback: [inter]));
  final generatedOn = DateTime.now();

  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      build: (context) => [
        pw.Text(title, style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold)),
        if (specialtyLabel != null) ...[
          pw.SizedBox(height: 4),
          pw.Text(specialtyLabel, style: const pw.TextStyle(fontSize: 12, color: PdfColors.grey700)),
        ],
        pw.SizedBox(height: 2),
        pw.Text(
          [l10n.pdfGeneratedOn(_formatDate(generatedOn)), if (versionNumber != null) l10n.pdfVersionLabel(versionNumber)]
              .join(' · '),
          style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey600),
        ),
        pw.SizedBox(height: 16),
        ...body,
        if ((observations ?? '').trim().isNotEmpty) ...[
          pw.SizedBox(height: 16),
          pw.Text(l10n.pdfObservationsLabel, style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11)),
          pw.SizedBox(height: 4),
          pw.Text(observations!, style: const pw.TextStyle(fontSize: 10)),
        ],
      ],
    ),
  );

  await Printing.layoutPdf(onLayout: (_) => doc.save());
}

pw.Widget _cell(String text, {bool bold = false, pw.Alignment alignment = pw.Alignment.centerLeft}) {
  return pw.Padding(
    padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 6),
    child: pw.Align(
      alignment: alignment,
      child: pw.Text(
        text,
        style: pw.TextStyle(fontSize: 10, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal),
      ),
    ),
  );
}

String _formatDate(DateTime date) {
  final day = date.day.toString().padLeft(2, '0');
  final month = date.month.toString().padLeft(2, '0');
  return '$day/$month/${date.year}';
}

/// Informe "Llegit i entès" d'un contingut (schema_v77): evidència de
/// formació per a auditories (ISO 9001 §7.2, acreditació, JCI).
Future<void> exportReadingReportPdf({
  required String title,
  required int versionNumber,
  required List<ReadingStatusRow> rows,
  required AppLocalizations l10n,
}) {
  String state(ReadingStatusRow r) => switch (r.state) {
        ReadingState.ok => l10n.readingStateOkShort,
        ReadingState.outdated => l10n.readingStateOutdated(r.confirmedVersion ?? 0),
        ReadingState.pending => l10n.readingStatePending,
      };
  final done = rows.where((r) => r.state == ReadingState.ok).length;
  return _layoutAndPrint(
    title: title,
    specialtyLabel: l10n.readingReportSubtitle,
    versionNumber: versionNumber,
    l10n: l10n,
    observations: null,
    body: [
      pw.Text(l10n.readingStatusSummary(done, rows.length), style: const pw.TextStyle(fontSize: 11)),
      pw.SizedBox(height: 10),
      pw.Table(
        border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
        columnWidths: const {
          0: pw.FlexColumnWidth(3),
          1: pw.FlexColumnWidth(2),
          2: pw.FlexColumnWidth(3),
          3: pw.FlexColumnWidth(2),
        },
        children: [
          pw.TableRow(
              repeat: true,
            decoration: const pw.BoxDecoration(color: PdfColors.grey200),
            children: [
              _cell(l10n.readingReportPerson, bold: true),
              _cell(l10n.readingReportVia, bold: true),
              _cell(l10n.readingReportState, bold: true),
              _cell(l10n.readingReportDate, bold: true),
            ],
          ),
          for (final r in rows)
            pw.TableRow(children: [
              _cell(r.displayName.isEmpty ? '—' : r.displayName),
              _cell(r.via ?? '—'),
              _cell([state(r), if (r.quizTotal != null) l10n.readingQuizPassed(r.quizTotal!)].join(' · ')),
              _cell(r.confirmedAt == null ? '—' : _formatDate(r.confirmedAt!)),
            ]),
        ],
      ),
    ],
  );
}

/// Informe de incidencias y acciones correctivas del centro. No dice quién
/// comunicó cada una, a propósito: un informe que señala a quien avisa hace
/// que se avise menos. Sí quién la resolvió y quién la verificó.
// ponytail: todas las incidencias (la API corta en 1000); filtro por fechas si algún centro lo pide.
Future<void> exportIncidentReportPdf({
  required String organizationName,
  required List<InstrumentIncident> incidents,
  required Map<String, String> instrumentNames,
  required Map<String, String> workspaceNames,
  required Map<String, String> memberNames,
  required AppLocalizations l10n,
}) {
  int count(IncidentStatus s) => incidents.where((i) => i.status == s).length;
  String who(String? id) {
    final name = memberNames[id] ?? '';
    return name.isEmpty ? l10n.deletedUserLabel : name;
  }

  pw.Widget line(String label, String? text) => (text ?? '').trim().isEmpty
      ? pw.SizedBox()
      : pw.RichText(
          overflow: pw.TextOverflow.span,
          text: pw.TextSpan(
            style: const pw.TextStyle(fontSize: 10),
            children: [
              pw.TextSpan(text: '$label: ', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
              pw.TextSpan(text: text),
            ],
          ),
        );

  return _layoutAndPrint(
    title: l10n.incidentCapaQueueTitle,
    specialtyLabel: organizationName,
    l10n: l10n,
    observations: null,
    body: [
      pw.Text(
        l10n.incidentReportSummary(
          incidents.length,
          count(IncidentStatus.open),
          count(IncidentStatus.resolved),
          count(IncidentStatus.verified),
        ),
        style: const pw.TextStyle(fontSize: 11),
      ),
      for (final i in incidents) ...[
        pw.SizedBox(height: 10),
        pw.Divider(height: 1, thickness: 0.5, color: PdfColors.grey400),
        pw.SizedBox(height: 6),
        pw.Text(
          [
            if (i.createdAt != null) _formatDate(i.createdAt!.toLocal()),
            instrumentNames[i.instrumentRefId] ?? i.instrumentRefId,
          ].join(' · '),
          style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold),
        ),
        pw.Text(
          [
            '${l10n.incidentSeverityLabel}: ${incidentSeverityValueLabel(l10n, i.severity)}',
            incidentStatusValueLabel(l10n, i.status),
            i.workspaceId == null ? l10n.incidentOrganizationScopeLabel : (workspaceNames[i.workspaceId] ?? ''),
          ].where((s) => s.isNotEmpty).join(' · '),
          style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700),
        ),
        pw.SizedBox(height: 3),
        line(l10n.descriptionLabel, i.description),
        line(l10n.rootCauseLabel, i.rootCause),
        line(l10n.correctiveActionLabel, i.correctiveAction),
        line(l10n.resolutionNotesLabel, i.resolutionNotes),
        if (i.resolvedAt != null)
          line(l10n.incidentStatusValueResolved, '${who(i.resolvedBy)}, ${_formatDate(i.resolvedAt!.toLocal())}'),
        if (i.verifiedAt != null)
          line(l10n.incidentStatusValueVerified, '${who(i.verifiedBy)}, ${_formatDate(i.verifiedAt!.toLocal())}'),
        line(l10n.verificationNotesLabel, i.verificationNotes),
      ],
    ],
  );
}

String competencyDetail(AppLocalizations l10n, Competency c, String Function(DateTime) date) => [
      switch (c.state) {
        CompetencyState.ok => null,
        CompetencyState.expired => l10n.competencyExpired,
        CompetencyState.outdated => l10n.competencyOutdated,
      },
      l10n.competencyValidatedBy(date(c.validatedAt), c.validatedByName ?? l10n.deletedUserLabel, c.versionNumber),
      if (c.validUntil != null) l10n.competencyValidUntil(date(c.validUntil!)),
    ].nonNulls.join(' · ');

/// Registre intern de competències d'una persona. Diu explícitament que no és
/// un títol oficial.
Future<void> exportCompetenciesPdf({
  required String personName,
  required String? organizationName,
  required List<Competency> items,
  required AppLocalizations l10n,
}) {
  return _layoutAndPrint(
    title: personName.isEmpty ? '—' : personName,
    specialtyLabel: [l10n.competenciesTitle, ?organizationName].join(' · '),
    l10n: l10n,
    observations: l10n.competencyReportNote,
    body: [
      pw.Table(
        border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
        columnWidths: const {0: pw.FlexColumnWidth(2), 1: pw.FlexColumnWidth(3)},
        children: [
          pw.TableRow(
            repeat: true,
            decoration: const pw.BoxDecoration(color: PdfColors.grey200),
            children: [_cell(l10n.competencyWhat, bold: true), _cell(l10n.readingReportState, bold: true)],
          ),
          for (final c in items) pw.TableRow(children: [_cell(c.title), _cell(competencyDetail(l10n, c, _formatDate))]),
        ],
      ),
    ],
  );
}

/// El que porta el codi QR. Ha de coincidir amb la ruta `/safata/:id` del
/// router i no es pot canviar: està imprès i enganxat a les caixes.
String trayQrUrl(String trayId) => '$appBaseUrl/#/safata/$trayId';

/// Etiquetes per retallar i enganxar a les caixes: dues columnes en un A4.
Future<void> exportTrayLabelsPdf({
  required List<({String id, String name})> trays,
  String? workspaceName,
}) async {
  final inter = pw.Font.ttf(await rootBundle.load('assets/fonts/Inter.ttf'));
  final doc = pw.Document(theme: pw.ThemeData.withFont(fontFallback: [inter]));
  const mm = PdfPageFormat.mm;
  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(12 * mm),
      build: (_) => [
        pw.Wrap(
          spacing: 4 * mm,
          runSpacing: 4 * mm,
          children: [
            for (final t in trays)
              pw.Container(
                width: 90 * mm,
                height: 40 * mm,
                padding: const pw.EdgeInsets.all(4 * mm),
                decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColors.grey500, width: 0.5)),
                child: pw.Row(
                  children: [
                    pw.BarcodeWidget(
                      // Nivell Q: es llegeix encara que l'etiqueta es gasti.
                      barcode: pw.Barcode.qrCode(errorCorrectLevel: pw.BarcodeQRCorrectionLevel.quartile),
                      data: trayQrUrl(t.id),
                      width: 32 * mm,
                      height: 32 * mm,
                    ),
                    pw.SizedBox(width: 4 * mm),
                    pw.Expanded(
                      child: pw.Column(
                        mainAxisAlignment: pw.MainAxisAlignment.center,
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          pw.Text(
                            t.name,
                            maxLines: 4,
                            overflow: pw.TextOverflow.clip,
                            style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold),
                          ),
                          if (workspaceName != null)
                            pw.Text(workspaceName, maxLines: 1, style: const pw.TextStyle(fontSize: 9)),
                          pw.SizedBox(height: 4),
                          pw.Text('Instriq', style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ],
    ),
  );
  await Printing.layoutPdf(onLayout: (_) => doc.save());
}

/// El registro de auditoría que se ve en pantalla. Con las fechas de la
/// primera y la última acción, para que se sepa qué periodo cubre.
Future<void> exportAuditLogPdf({required List<AuditEntry> entries, required AppLocalizations l10n}) {
  String date(AuditEntry e) => e.createdAt == null ? '' : _formatDate(e.createdAt!.toLocal());
  return _layoutAndPrint(
    title: l10n.auditLogTitle,
    specialtyLabel: l10n.auditReportSummary(entries.length, date(entries.last), date(entries.first)),
    l10n: l10n,
    observations: null,
    body: [
      pw.Table(
        border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
        columnWidths: const {0: pw.FlexColumnWidth(2), 1: pw.FlexColumnWidth(3), 2: pw.FlexColumnWidth(6)},
        children: [
          pw.TableRow(
            repeat: true,
            decoration: const pw.BoxDecoration(color: PdfColors.grey200),
            children: [
              _cell(l10n.readingReportDate, bold: true),
              _cell(l10n.readingReportPerson, bold: true),
              _cell(l10n.auditReportAction, bold: true),
            ],
          ),
          for (final e in entries)
            pw.TableRow(children: [
              _cell(date(e)),
              _cell(e.actorDisplayName ?? l10n.deletedUserLabel),
              _cell([
                auditActionLabel(l10n, e),
                auditEntityDescription(l10n, e),
                e.workspaceName,
              ].whereType<String>().join(' · ')),
            ]),
        ],
      ),
    ],
  );
}
