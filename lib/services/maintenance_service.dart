import 'package:supabase_flutter/supabase_flutter.dart';

import '../utils/ref_resolver.dart';

typedef MaintenanceDue = ({String infoId, ResolvedRef instrument, DateTime dueOn});

/// Instrumental amb el manteniment endarrerit o a menys de 30 dies
/// (schema_v83). El servidor només en torna a qui pot editar a l'espai.
class MaintenanceService {
  MaintenanceService._();
  static final MaintenanceService instance = MaintenanceService._();

  SupabaseClient get _client => Supabase.instance.client;

  Future<List<MaintenanceDue>> fetchDue() async {
    final rows = (await _client.rpc('my_maintenance_due') as List<dynamic>).cast<Map<String, dynamic>>();
    final refs = await Future.wait([
      for (final r in rows) resolveRef(r['instrument_ref_type'] as String, r['instrument_ref_id'] as String),
    ]);
    return [
      for (final (i, r) in rows.indexed)
        if (refs[i] != null)
          (infoId: r['info_id'] as String, instrument: refs[i]!, dueOn: DateTime.parse(r['due_on'] as String)),
    ];
  }

  Future<void> recordDone(String infoId) => _client.rpc('record_maintenance', params: {'p_info_id': infoId});
}
