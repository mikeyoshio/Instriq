enum CompetencyState { ok, outdated, expired }

/// «Ho sap fer», signat per qui aprova a l'espai (schema_v83).
class Competency {
  final String id;
  final String userId;
  final String displayName;
  final String refType;
  final String refId;
  final String title;
  final int versionNumber;
  final String? validatedByName;
  final DateTime validatedAt;
  final DateTime? validUntil;

  /// outdated: hi ha hagut un canvi important des que es va validar.
  final CompetencyState state;
  final bool canManage;

  const Competency({
    required this.id,
    required this.userId,
    required this.displayName,
    required this.refType,
    required this.refId,
    required this.title,
    required this.versionNumber,
    this.validatedByName,
    required this.validatedAt,
    this.validUntil,
    required this.state,
    this.canManage = false,
  });

  factory Competency.fromRow(Map<String, dynamic> r) => Competency(
        id: r['id'] as String,
        userId: r['user_id'] as String,
        displayName: (r['display_name'] as String?) ?? '',
        refType: r['ref_type'] as String,
        refId: r['ref_id'] as String,
        title: (r['title'] as String?) ?? '',
        versionNumber: r['version_number'] as int,
        validatedByName: r['validated_by_name'] as String?,
        validatedAt: DateTime.parse(r['validated_at'] as String).toLocal(),
        validUntil: DateTime.tryParse((r['valid_until'] as String?) ?? ''),
        state: switch (r['state']) {
          'expired' => CompetencyState.expired,
          'outdated' => CompetencyState.outdated,
          _ => CompetencyState.ok,
        },
        canManage: r['can_manage'] as bool? ?? false,
      );
}
