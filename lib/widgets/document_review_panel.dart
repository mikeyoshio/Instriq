import 'package:flutter/material.dart';

import '../design_system/tokens.dart';
import '../l10n/app_localizations.dart';
import '../models/group_document.dart';
import '../services/group_document_service.dart';

/// "Revisar antes del…" o "Revisión caducada el…".
String reviewDateText(BuildContext context, DateTime nextReviewOn) {
  final l10n = AppLocalizations.of(context)!;
  final date = MaterialLocalizations.of(context).formatShortDate(nextReviewOn);
  return isReviewOverdue(nextReviewOn, DateTime.now()) ? l10n.reviewOverdueOn(date) : l10n.reviewDueOn(date);
}

/// Fecha de revisión de una técnica o protocolo (schema_v81). La ve todo el
/// mundo; ponerla y confirmar que sigue vigente, solo quien aprueba.
class DocumentReviewPanel extends StatelessWidget {
  final GroupDocument document;
  final bool canReview;
  final Future<void> Function() onChanged;

  const DocumentReviewPanel({super.key, required this.document, required this.canReview, required this.onChanged});

  Future<void> _save(BuildContext context, int? months) async {
    final l10n = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await GroupDocumentService.instance.setReview(document.id, months);
      await onChanged();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.saveError(e.toString()))));
    }
  }

  Future<void> _pickInterval(BuildContext context) async {
    final l10n = AppLocalizations.of(context)!;
    final current = document.reviewIntervalMonths;
    // 0 = sin fecha (null es cerrar el diálogo sin elegir).
    final months = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(l10n.reviewIntervalTitle),
        children: [
          for (final m in {6, 12, 24, 36, ?current, if (current != null) 0})
            ListTile(
              title: Text(m == 0 ? l10n.reviewNone : l10n.reviewEveryMonths(m)),
              trailing: m == current ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(ctx, m),
            ),
        ],
      ),
    );
    // Elegir el mismo plazo contaría como una revisión: eso tiene su botón.
    if (months == null || months == current || !context.mounted) return;
    await _save(context, months == 0 ? null : months);
  }

  Future<void> _confirmStillValid(BuildContext context) async {
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.reviewStillValidAction),
        content: Text(l10n.reviewStillValidBody(document.publishedVersion?.title ?? '')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(l10n.cancel)),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l10n.reviewStillValidAction)),
        ],
      ),
    );
    if (confirmed == true && context.mounted) await _save(context, document.reviewIntervalMonths);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final next = document.nextReviewOn;
    if (next == null && !canReview) return const SizedBox.shrink();
    final overdue = next != null && isReviewOverdue(next, DateTime.now());
    final color = overdue ? Theme.of(context).colorScheme.error : Theme.of(context).colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.only(bottom: InstriqSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (next != null)
            Row(
              children: [
                Icon(overdue ? Icons.event_busy_outlined : Icons.event_repeat_outlined, size: 18, color: color),
                const SizedBox(width: InstriqSpacing.sm),
                Expanded(child: Text(reviewDateText(context, next), style: TextStyle(color: color))),
              ],
            ),
          if (canReview)
            Wrap(
              spacing: InstriqSpacing.sm,
              children: [
                if (next != null)
                  TextButton(
                    onPressed: () => _confirmStillValid(context),
                    child: Text(l10n.reviewStillValidAction),
                  ),
                TextButton.icon(
                  icon: const Icon(Icons.event_outlined, size: 18),
                  label: Text(next == null ? l10n.reviewSetAction : l10n.reviewChangeAction),
                  onPressed: () => _pickInterval(context),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
