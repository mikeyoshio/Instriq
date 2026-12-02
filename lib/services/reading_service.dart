import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/reading.dart';

/// "Llegit i entès" i pla d'acollida -- tot passa pels RPC de
/// supabase/schema_v77_read_and_understood.sql (autorització al servidor).
class ReadingService {
  ReadingService._();
  static final ReadingService instance = ReadingService._();

  SupabaseClient get _client => Supabase.instance.client;

  Future<List<PendingReading>> fetchMyPending() async {
    final rows = await _client.rpc('my_pending_readings');
    return (rows as List).map((r) => PendingReading.fromRow((r as Map).cast<String, dynamic>())).toList();
  }

  Future<MyReadingState?> fetchMyState(String refType, String refId) async {
    final rows = await _client.rpc('my_reading_state', params: {'p_ref_type': refType, 'p_ref_id': refId});
    final list = rows as List;
    return list.isEmpty ? null : MyReadingState.fromRow((list.first as Map).cast<String, dynamic>());
  }

  Future<void> confirm(String refType, String refId) =>
      _client.rpc('confirm_reading', params: {'p_ref_type': refType, 'p_ref_id': refId});

  Future<void> assign({
    required String refType,
    required String refId,
    List<String> teamIds = const [],
    List<String> userIds = const [],
    DateTime? dueDate,
  }) =>
      _client.rpc('assign_reading', params: {
        'p_ref_type': refType,
        'p_ref_id': refId,
        'p_team_ids': teamIds,
        'p_user_ids': userIds,
        'p_due_date': dueDate == null ? null : _day(dueDate),
      });

  Future<List<ReadingStatusRow>> fetchStatus(String refType, String refId) async {
    final rows = await _client.rpc('reading_status', params: {'p_ref_type': refType, 'p_ref_id': refId});
    return (rows as List).map((r) => ReadingStatusRow.fromRow((r as Map).cast<String, dynamic>())).toList();
  }

  /// Abans d'aprovar: `minor = true` vol dir que no cal tornar-ho a llegir.
  Future<void> markVersionMinor(String refType, String versionId, bool minor) => _client.rpc(
        'mark_version_minor',
        params: {'p_ref_type': refType, 'p_version_id': versionId, 'p_minor': minor},
      );

  static String _day(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}
