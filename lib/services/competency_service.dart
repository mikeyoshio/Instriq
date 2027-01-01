import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/competency.dart';

/// Competències validades: tot passa pels RPC de
/// supabase/schema_v83_originals_competencies_maintenance.sql.
class CompetencyService {
  CompetencyService._();
  static final CompetencyService instance = CompetencyService._();

  SupabaseClient get _client => Supabase.instance.client;

  /// Les meves i, si aprovo en algun espai, les de la gent d'aquell espai.
  Future<List<Competency>> fetch() async {
    final rows = await _client.rpc('list_competencies') as List<dynamic>;
    return [for (final r in rows) Competency.fromRow((r as Map).cast<String, dynamic>())];
  }

  Future<void> validate({
    required String userId,
    required String refType,
    required String refId,
    DateTime? validUntil,
  }) =>
      _client.rpc('validate_competency', params: {
        'p_user_id': userId,
        'p_ref_type': refType,
        'p_ref_id': refId,
        'p_valid_until': validUntil?.toIso8601String().split('T').first,
      });

  Future<void> revoke(String id) => _client.rpc('revoke_competency', params: {'p_id': id});
}
