import 'group_document_version.dart';

enum DocumentKind { technique, protocol }

extension DocumentKindLabel on DocumentKind {
  String get label {
    switch (this) {
      case DocumentKind.technique:
        return 'Técnica quirúrgica';
      case DocumentKind.protocol:
        return 'Protocolo';
    }
  }

  String get dbValue => name;

  static DocumentKind fromDb(String value) {
    return DocumentKind.values.firstWhere((k) => k.dbValue == value);
  }
}

/// La revisión caduca al día siguiente de su fecha, no el mismo día.
bool isReviewOverdue(DateTime nextReviewOn, DateTime now) =>
    DateTime(now.year, now.month, now.day).isAfter(nextReviewOn);

/// Cabecera de un documento de conocimiento propio de un grupo: técnica
/// quirúrgica o protocolo. El contenido vive en [GroupDocumentVersion] — esta
/// clase solo identifica el documento y, si existe, su versión publicada.
class GroupDocument {
  final String id;
  final DocumentKind kind;
  final String workspaceId;
  final String? createdBy;
  final DateTime? createdAt;
  final String? publishedVersionId;
  final GroupDocumentVersion? publishedVersion;

  /// Cada cuántos meses hay que revisarlo y cuándo toca (schema_v81). Nulos
  /// si nadie le ha puesto fecha de revisión.
  final int? reviewIntervalMonths;
  final DateTime? nextReviewOn;

  const GroupDocument({
    required this.id,
    required this.kind,
    required this.workspaceId,
    this.createdBy,
    this.createdAt,
    this.publishedVersionId,
    this.publishedVersion,
    this.reviewIntervalMonths,
    this.nextReviewOn,
  });

  Map<String, dynamic> toRow({required String organizationId}) => {
        'organization_id': organizationId,
        'workspace_id': workspaceId,
        'kind': kind.dbValue,
      };

  GroupDocument copyWith({
    String? publishedVersionId,
    GroupDocumentVersion? publishedVersion,
  }) {
    return GroupDocument(
      id: id,
      kind: kind,
      workspaceId: workspaceId,
      createdBy: createdBy,
      createdAt: createdAt,
      publishedVersionId: publishedVersionId ?? this.publishedVersionId,
      publishedVersion: publishedVersion ?? this.publishedVersion,
      reviewIntervalMonths: reviewIntervalMonths,
      nextReviewOn: nextReviewOn,
    );
  }

  factory GroupDocument.fromRow(Map<String, dynamic> row) {
    final versionRow = row['published_version'] as Map<String, dynamic>?;
    return GroupDocument(
      id: row['id'] as String,
      kind: DocumentKindLabel.fromDb(row['kind'] as String),
      workspaceId: row['workspace_id'] as String,
      createdBy: row['created_by'] as String?,
      createdAt: row['created_at'] != null ? DateTime.tryParse(row['created_at'] as String) : null,
      publishedVersionId: row['published_version_id'] as String?,
      publishedVersion: versionRow != null ? GroupDocumentVersion.fromRow(versionRow) : null,
      reviewIntervalMonths: row['review_interval_months'] as int?,
      nextReviewOn: DateTime.tryParse(row['next_review_on'] as String? ?? ''),
    );
  }

  /// Fila completa para [OfflineCacheService] — misma forma que devuelve
  /// Supabase (con `published_version` anidado), reutilizable con [fromRow].
  Map<String, dynamic> toCacheRow() => {
        'id': id,
        'kind': kind.dbValue,
        'workspace_id': workspaceId,
        'created_by': createdBy,
        'created_at': createdAt?.toIso8601String(),
        'published_version_id': publishedVersionId,
        'published_version': publishedVersion?.toCacheRow(),
        'review_interval_months': reviewIntervalMonths,
        'next_review_on': nextReviewOn?.toIso8601String(),
      };
}
