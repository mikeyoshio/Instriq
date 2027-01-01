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

  /// [version]: la que tenia davant qui confirma. Si mentrestant se n'ha
  /// publicat una altra, el servidor ho refusa (schema_v78).
  /// [answers]: només si té preguntes (schema_v82); si n'hi ha d'incorrectes,
  /// llença [ReadingQuizWrong] i no queda res registrat.
  Future<void> confirm(String refType, String refId, int? version, {List<int>? answers}) async {
    try {
      await _client.rpc('confirm_reading', params: {
        'p_ref_type': refType,
        'p_ref_id': refId,
        'p_expected_version': version,
        'p_answers': ?answers,
      });
    } on PostgrestException catch (e) {
      if (e.code == 'IQ002') throw ReadingQuizWrong.fromDetail(e.details);
      rethrow;
    }
  }

  /// Les preguntes per a qui llegeix, sense la resposta. Buit si no en té.
  Future<List<ReadingQuestion>> fetchQuiz(String refType, String refId) async {
    try {
      return _questions(await _client.rpc('reading_quiz', params: {'p_ref_type': refType, 'p_ref_id': refId}));
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST202') return const []; // sense schema_v82 encara
      rethrow;
    }
  }

  Future<List<ReadingQuestion>> fetchQuestionsForEdit(String refType, String refId) async => _questions(
      await _client.rpc('reading_questions_for_edit', params: {'p_ref_type': refType, 'p_ref_id': refId}));

  Future<void> saveQuestions(String refType, String refId, List<ReadingQuestion> questions) =>
      _client.rpc('set_reading_questions', params: {
        'p_ref_type': refType,
        'p_ref_id': refId,
        'p_questions': [for (final q in questions) q.toJson()],
      });

  static List<ReadingQuestion> _questions(Object? rows) => [
        for (final r in (rows as List?) ?? const []) ReadingQuestion.fromJson((r as Map).cast<String, dynamic>()),
      ];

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

  // ---------------------------------------------------------------- acollida

  /// Tot el contingut publicat que pot veure qui supervisa (RLS), per triar
  /// què entra en un pla d'acollida.
  Future<List<ReadingRef>> fetchPickableContent() async {
    final results = await Future.wait([
      _client.from('group_documents').select('id, published_version:published_version_id(title)').not('published_version_id', 'is', null),
      _client.from('trays').select('id, published_version:published_version_id(name)').not('published_version_id', 'is', null),
      _client
          .from('preference_cards')
          .select('id, published_version:published_version_id(procedure_name)')
          .not('published_version_id', 'is', null),
    ]);
    List<ReadingRef> map(Object rows, String refType, String titleKey) => (rows as List)
        .map((r) {
          final row = (r as Map).cast<String, dynamic>();
          final v = (row['published_version'] as Map?)?.cast<String, dynamic>();
          return ReadingRef(refType: refType, refId: row['id'] as String, title: (v?[titleKey] as String?) ?? '');
        })
        .toList()
      ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    return [
      ...map(results[0], 'group_document', 'title'),
      ...map(results[1], 'tray', 'name'),
      ...map(results[2], 'preference_card', 'procedure_name'),
    ];
  }

  Future<List<OnboardingPlan>> fetchPlans() async {
    final rows = await _client
        .from('onboarding_plans')
        .select('id, name, onboarding_plan_items(ref_type, ref_id, position)')
        .order('created_at');
    return (rows as List).map((r) => OnboardingPlan.fromRow((r as Map).cast<String, dynamic>())).toList();
  }

  Future<String> savePlan({String? id, required String name, required List<ReadingRef> items}) async {
    final result = await _client.rpc('save_onboarding_plan', params: {
      'p_plan_id': id,
      'p_name': name,
      'p_items': [for (final i in items) {'ref_type': i.refType, 'ref_id': i.refId}],
    });
    return result as String;
  }

  Future<void> deletePlan(String id) => _client.rpc('delete_onboarding_plan', params: {'p_plan_id': id});

  Future<void> assignPlan(String planId, String userId, DateTime? dueDate) => _client.rpc(
        'assign_onboarding_plan',
        params: {'p_plan_id': planId, 'p_user_id': userId, 'p_due_date': dueDate == null ? null : _day(dueDate)},
      );

  Future<void> unassignPlan(String planId, String userId) =>
      _client.rpc('unassign_onboarding_plan', params: {'p_plan_id': planId, 'p_user_id': userId});

  Future<List<OnboardingProgressRow>> fetchPlanProgress(String planId) async {
    final rows = await _client.rpc('onboarding_progress', params: {'p_plan_id': planId});
    return (rows as List).map((r) => OnboardingProgressRow.fromRow((r as Map).cast<String, dynamic>())).toList();
  }

  static String _day(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}
