enum GroupDocumentVersionStatus { draft, inReview, published, archived }

/// Un paso de un protocolo/técnica, con categoría de texto libre opcional
/// (ej. "Preoperatorio", "Anestesia"...). No es un enum: Instriq documenta
/// tanto checklists de seguridad (categorías tipo OMS) como técnicas
/// quirúrgicas paso a paso donde esas categorías fijas no encajan.
///
/// Compatibilidad hacia atrás: el jsonb de `steps` guardaba antes un array
/// de strings planos. [ProtocolStep.fromDynamic] interpreta ese formato
/// antiguo como un paso sin categoría, así que el contenido existente en
/// Supabase sigue funcionando sin migración ni pérdida de datos.
class ProtocolStep {
  final String? category;
  final String text;

  const ProtocolStep({this.category, required this.text});

  Map<String, dynamic> toJson() => {
        'category': category,
        'text': text,
      };

  factory ProtocolStep.fromDynamic(dynamic value) {
    if (value is String) {
      return ProtocolStep(text: value);
    }
    if (value is Map) {
      final map = value.cast<String, dynamic>();
      return ProtocolStep(
        category: map['category'] as String?,
        text: map['text'] as String? ?? '',
      );
    }
    return ProtocolStep(text: value.toString());
  }
}

/// Un ítem de material fungible/consumible necessari per a la tècnica (gases,
/// draps, implants...) — mai instrumental reutilitzable (això ja es cobreix a
/// [GroupDocumentVersion.relatedInstrumentIds]/`relatedTrayIds`) ni sutures
/// (`relatedSutureIds`, catàleg propi). Mateix criteri que [ProtocolStep]:
/// text lliure, no un catàleg tancat — cada centre necessita coses diferents.
class ConsumableItem {
  final String name;
  final String? quantity;
  final String? notes;

  const ConsumableItem({required this.name, this.quantity, this.notes});

  Map<String, dynamic> toJson() => {
        'name': name,
        'quantity': quantity,
        'notes': notes,
      };

  factory ConsumableItem.fromDynamic(dynamic value) {
    if (value is Map) {
      final map = value.cast<String, dynamic>();
      return ConsumableItem(
        name: map['name'] as String? ?? '',
        quantity: map['quantity'] as String?,
        notes: map['notes'] as String?,
      );
    }
    return ConsumableItem(name: value.toString());
  }
}

extension GroupDocumentVersionStatusLabel on GroupDocumentVersionStatus {
  String get label {
    switch (this) {
      case GroupDocumentVersionStatus.draft:
        return 'Borrador';
      case GroupDocumentVersionStatus.inReview:
        return 'En revisión';
      case GroupDocumentVersionStatus.published:
        return 'Publicada';
      case GroupDocumentVersionStatus.archived:
        return 'Archivada';
    }
  }

  String get dbValue {
    switch (this) {
      case GroupDocumentVersionStatus.draft:
        return 'draft';
      case GroupDocumentVersionStatus.inReview:
        return 'in_review';
      case GroupDocumentVersionStatus.published:
        return 'published';
      case GroupDocumentVersionStatus.archived:
        return 'archived';
    }
  }

  static GroupDocumentVersionStatus fromDb(String value) {
    switch (value) {
      case 'draft':
        return GroupDocumentVersionStatus.draft;
      case 'in_review':
        return GroupDocumentVersionStatus.inReview;
      case 'published':
        return GroupDocumentVersionStatus.published;
      case 'archived':
        return GroupDocumentVersionStatus.archived;
      default:
        throw ArgumentError('Estado de versión desconocido: $value');
    }
  }
}

/// Una versión concreta del contenido de un [GroupDocument]. El contenido
/// (título, pasos, instrumental relacionado...) vive aquí, no en la cabecera:
/// cada edición crea una versión nueva en vez de sobrescribir la anterior.
class GroupDocumentVersion {
  final String id;
  final String documentId;
  final int versionNumber;
  final GroupDocumentVersionStatus status;
  final String title;

  /// Texto libre heredado, ya no se escribe desde código nuevo (ver
  /// [specialtyId]) — se conserva solo para mostrar filas antiguas sin migrar.
  final String? specialty;

  /// FK a `specialties` (Fase C). Fuente de verdad para código nuevo; puede
  /// ser null en filas antiguas que todavía no se han migrado (en ese caso
  /// [specialty] conserva el texto original).
  final String? specialtyId;
  final String? content;
  final List<ProtocolStep> steps;
  final List<String> relatedInstrumentIds;
  final List<String> relatedTrayIds;
  final List<ConsumableItem> consumables;
  final String? patientPositioning;
  final String? anesthesiaNotes;
  final List<String> relatedSutureIds;
  final String? authorId;
  final String? comment;
  final String? basedOnVersionId;
  final String? approvedBy;
  final DateTime? approvedAt;
  final DateTime? createdAt;
  final String? sourceReference;
  final String? clinicallyReviewedBy;
  final DateTime? clinicallyReviewedAt;
  final String? clinicalReviewNotes;

  /// PDF original a Storage (schema_v83). No va en [toRow]: es canvia amb
  /// `GroupDocumentService.attachPdf`/`removeAttachment`.
  final String? attachmentPath;
  final String? attachmentName;

  /// true si esta versión solo existe localmente todavía: se creó/editó sin
  /// conexión y está esperando en [SyncQueueService] a subirse. No se envía
  /// nunca al servidor (no aparece en [toRow]) — es puramente informativo
  /// para que la UI muestre el aviso "Pendiente de sincronizar".
  final bool pendingSync;

  const GroupDocumentVersion({
    required this.id,
    required this.documentId,
    required this.versionNumber,
    required this.status,
    required this.title,
    this.specialty,
    this.specialtyId,
    this.content,
    this.steps = const [],
    this.relatedInstrumentIds = const [],
    this.relatedTrayIds = const [],
    this.consumables = const [],
    this.patientPositioning,
    this.anesthesiaNotes,
    this.relatedSutureIds = const [],
    this.authorId,
    this.comment,
    this.basedOnVersionId,
    this.approvedBy,
    this.approvedAt,
    this.createdAt,
    this.sourceReference,
    this.clinicallyReviewedBy,
    this.clinicallyReviewedAt,
    this.clinicalReviewNotes,
    this.attachmentPath,
    this.attachmentName,
    this.pendingSync = false,
  });

  Map<String, dynamic> toRow() => {
        'title': title,
        'specialty_id': specialtyId,
        'content': content,
        'steps': steps.map((s) => s.toJson()).toList(),
        'related_instrument_ids': relatedInstrumentIds,
        'related_tray_ids': relatedTrayIds,
        'consumables': consumables.map((c) => c.toJson()).toList(),
        'patient_positioning': patientPositioning,
        'anesthesia_notes': anesthesiaNotes,
        'related_suture_ids': relatedSutureIds,
        'comment': comment,
      };

  /// [clearSpecialtyId]/[clearContent]/[clearPatientPositioning]/
  /// [clearAnesthesiaNotes]: al ser campos nullable, pasar `null` en el valor
  /// correspondiente no basta para vaciarlos (se confundiría con "no lo
  /// toques") — hay que pedirlo explícitamente.
  GroupDocumentVersion copyWith({
    String? title,
    String? specialtyId,
    bool clearSpecialtyId = false,
    String? content,
    bool clearContent = false,
    List<ProtocolStep>? steps,
    List<String>? relatedInstrumentIds,
    List<String>? relatedTrayIds,
    List<ConsumableItem>? consumables,
    String? patientPositioning,
    bool clearPatientPositioning = false,
    String? anesthesiaNotes,
    bool clearAnesthesiaNotes = false,
    List<String>? relatedSutureIds,
    String? comment,
    bool? pendingSync,
  }) {
    return GroupDocumentVersion(
      id: id,
      documentId: documentId,
      versionNumber: versionNumber,
      status: status,
      title: title ?? this.title,
      specialty: specialty,
      specialtyId: clearSpecialtyId ? null : (specialtyId ?? this.specialtyId),
      content: clearContent ? null : (content ?? this.content),
      steps: steps ?? this.steps,
      relatedInstrumentIds: relatedInstrumentIds ?? this.relatedInstrumentIds,
      relatedTrayIds: relatedTrayIds ?? this.relatedTrayIds,
      consumables: consumables ?? this.consumables,
      patientPositioning:
          clearPatientPositioning ? null : (patientPositioning ?? this.patientPositioning),
      anesthesiaNotes: clearAnesthesiaNotes ? null : (anesthesiaNotes ?? this.anesthesiaNotes),
      relatedSutureIds: relatedSutureIds ?? this.relatedSutureIds,
      authorId: authorId,
      comment: comment ?? this.comment,
      basedOnVersionId: basedOnVersionId,
      approvedBy: approvedBy,
      approvedAt: approvedAt,
      createdAt: createdAt,
      attachmentPath: attachmentPath,
      attachmentName: attachmentName,
      pendingSync: pendingSync ?? this.pendingSync,
    );
  }

  /// Formato usado tanto por las filas de Supabase como por
  /// [OfflineCacheService] (que cachea la misma forma en `shared_preferences`
  /// para no duplicar lógica de parseo).
  factory GroupDocumentVersion.fromRow(Map<String, dynamic> row) {
    return GroupDocumentVersion(
      id: row['id'] as String,
      documentId: row['document_id'] as String,
      versionNumber: row['version_number'] as int,
      status: GroupDocumentVersionStatusLabel.fromDb(row['status'] as String),
      title: row['title'] as String? ?? '',
      specialty: row['specialty'] as String?,
      specialtyId: row['specialty_id'] as String?,
      content: row['content'] as String?,
      steps: (row['steps'] as List<dynamic>? ?? []).map(ProtocolStep.fromDynamic).toList(),
      relatedInstrumentIds:
          (row['related_instrument_ids'] as List<dynamic>? ?? []).map((e) => e.toString()).toList(),
      relatedTrayIds: (row['related_tray_ids'] as List<dynamic>? ?? []).map((e) => e.toString()).toList(),
      consumables:
          (row['consumables'] as List<dynamic>? ?? []).map(ConsumableItem.fromDynamic).toList(),
      patientPositioning: row['patient_positioning'] as String?,
      anesthesiaNotes: row['anesthesia_notes'] as String?,
      relatedSutureIds:
          (row['related_suture_ids'] as List<dynamic>? ?? []).map((e) => e.toString()).toList(),
      authorId: row['author_id'] as String?,
      comment: row['comment'] as String?,
      basedOnVersionId: row['based_on_version_id'] as String?,
      approvedBy: row['approved_by'] as String?,
      approvedAt: row['approved_at'] != null ? DateTime.tryParse(row['approved_at'] as String) : null,
      createdAt: row['created_at'] != null ? DateTime.tryParse(row['created_at'] as String) : null,
      sourceReference: row['source_reference'] as String?,
      clinicallyReviewedBy: row['clinically_reviewed_by'] as String?,
      clinicallyReviewedAt:
          row['clinically_reviewed_at'] != null ? DateTime.tryParse(row['clinically_reviewed_at'] as String) : null,
      clinicalReviewNotes: row['clinical_review_notes'] as String?,
      attachmentPath: row['attachment_path'] as String?,
      attachmentName: row['attachment_name'] as String?,
      pendingSync: row['pending_sync'] as bool? ?? false,
    );
  }

  /// Fila completa para cachear en [OfflineCacheService] (a diferencia de
  /// [toRow], incluye también los campos identificadores/gestionados por la
  /// BD para poder reconstruir el objeto entero al leer de caché).
  Map<String, dynamic> toCacheRow() => {
        'id': id,
        'document_id': documentId,
        'version_number': versionNumber,
        'status': status.dbValue,
        'title': title,
        'specialty': specialty,
        'specialty_id': specialtyId,
        'content': content,
        'steps': steps.map((s) => s.toJson()).toList(),
        'related_instrument_ids': relatedInstrumentIds,
        'related_tray_ids': relatedTrayIds,
        'consumables': consumables.map((c) => c.toJson()).toList(),
        'patient_positioning': patientPositioning,
        'anesthesia_notes': anesthesiaNotes,
        'related_suture_ids': relatedSutureIds,
        'author_id': authorId,
        'comment': comment,
        'based_on_version_id': basedOnVersionId,
        'approved_by': approvedBy,
        'approved_at': approvedAt?.toIso8601String(),
        'created_at': createdAt?.toIso8601String(),
        'attachment_path': attachmentPath,
        'attachment_name': attachmentName,
        'pending_sync': pendingSync,
      };
}
