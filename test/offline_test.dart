import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:instriq/models/surgical_slot.dart';
import 'package:instriq/services/offline_cache_service.dart';
import 'package:instriq/services/profile_service.dart';
import 'package:instriq/services/progress_service.dart';
import 'package:instriq/services/surgical_slot_service.dart';
import 'package:instriq/services/workspace_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Sessió desada com la deixaria l'app; `aal2` no cal (cap factor MFA).
class _SavedSession extends LocalStorage {
  const _SavedSession();
  @override
  Future<void> initialize() async {}
  @override
  Future<bool> hasAccessToken() async => true;
  @override
  Future<String?> accessToken() async {
    final exp = DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/ 1000;
    String part(Object o) => base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
    return jsonEncode({
      'access_token': '${part({'alg': 'HS256'})}.${part({'sub': 'u1', 'exp': exp})}.x',
      'token_type': 'bearer',
      'expires_in': 3600,
      'expires_at': exp,
      'refresh_token': 'r',
      'user': {'id': 'u1', 'aud': 'authenticated', 'app_metadata': {}, 'user_metadata': {}, 'created_at': '2026-01-01T00:00:00Z'},
    });
  }

  @override
  Future<void> persistSession(String persistSessionString) async {}
  @override
  Future<void> removePersistedSession() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  var online = true;
  final learned = <String, Map<String, dynamic>>{
    'pinza_x': {'ref_type': 'catalog', 'ref_id': 'pinza_x', 'learned_at': null, 'box': 4, 'next_review_at': null},
  };
  var quiz = <String, dynamic>{'altre': 9};

  Future<http.Response> server(http.Request req) async {
    if (!online) throw http.ClientException('Failed to fetch');
    http.Response ok(Object? body) => http.Response(jsonEncode(body), 200,
        headers: {'content-type': 'application/json'}, request: req);
    switch (req.url.pathSegments.last) {
      case 'learning_progress':
        if (req.method == 'GET') return ok(learned.values.toList());
        if (req.method == 'DELETE') learned.clear();
        if (req.method == 'POST') {
          for (final row in (jsonDecode(req.body) as List).cast<Map<String, dynamic>>()) {
            learned[row['ref_id'] as String] = {'box': 1, ...?learned[row['ref_id']], ...row};
          }
        }
        return http.Response('', 201, request: req);
      case 'profiles':
        if (req.method == 'PATCH') {
          quiz = (jsonDecode(req.body) as Map)['quiz_best_scores'] as Map<String, dynamic>;
          return http.Response('', 204, request: req);
        }
        return ok([
          {'quiz_best_scores': quiz, 'organization_id': 'o1', 'is_admin': true, 'organizations': {'name': 'Hospital'}}
        ]);
      case 'workspaces':
        return ok([
          {'id': 'w1', 'organization_id': 'o1', 'name': 'Traumatologia', 'created_at': '2026-01-01T00:00:00Z'}
        ]);
      case 'my_workspace_role':
        return ok('approver');
      case 'surgical_slots':
        return ok([
          for (final h in [8, 32])
            {
              'id': 's$h', 'organization_id': 'o1', 'workspace_id': 'w1', 'surgeon_id': 'c1', 'status': 'scheduled',
              'starts_at': DateTime(2027, 2, 15, h).toUtc().toIso8601String(),
              'ends_at': DateTime(2027, 2, 15, h + 1).toUtc().toIso8601String(),
            }
        ]);
      default:
        return ok([]);
    }
  }

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://localhost',
      publishableKey: 'k',
      httpClient: MockClient(server),
      authOptions: const FlutterAuthClientOptions(
          localStorage: _SavedSession(), autoRefreshToken: false, detectSessionInUri: false),
    );
    await ProgressService.instance.init();
  });

  /// L'app es tanca i es torna a obrir: només queda el que hi ha desat.
  test('progress made with no network survives a restart and is sent later', () async {
    final p = ProgressService.instance;
    online = false;
    await p.syncFromServer(); // mai no ha pogut baixar res
    await p.toggleLearned('pinza_x');
    await p.recordReviewResult('tisora_y', true);
    await p.saveQuizResult('general', 7, 10);
    await pumpEventQueue();
    expect(p.hasPending, true);
    expect(learned['pinza_x']!['learned_at'], null);

    p.clear();
    expect(p.isLearned('pinza_x'), false);
    await p.syncFromServer(); // torna a obrir, encara sense xarxa
    expect(p.isLearned('pinza_x'), true);
    expect(p.boxFor('tisora_y'), 2);
    expect(p.quizBestScore('general'), 7);

    online = true;
    await p.syncFromServer();
    await pumpEventQueue();
    expect(p.hasPending, false);
    expect(learned['pinza_x']!['learned_at'], isNotNull);
    expect(learned['pinza_x']!['box'], 4, reason: 'la caixa del servidor no es trepitja');
    expect(learned['tisora_y']!['box'], 2);
    expect(quiz, {'altre': 9, 'general': 7});

    online = false;
    await p.resetProgress();
    await p.toggleLearned('nova_z');
    await pumpEventQueue();
    online = true;
    await p.syncFromServer();
    await pumpEventQueue();
    expect(learned.keys, ['nova_z']);
    expect(quiz, isEmpty);
  });

  test('profile, spaces, role and tomorrow\'s agenda open with no network', () async {
    Future<void> load() async {
      await ProfileService.instance.loadProfile();
      await WorkspaceService.instance.fetchWorkspaces();
    }

    final cache = OfflineCacheService.instance;
    Future<List<SurgicalSlot>> day(int d) =>
        SurgicalSlotService.instance.fetchForDay(DateTime(2027, 2, d), organizationId: 'o1');

    online = true;
    await load();
    await WorkspaceService.instance.fetchMyRole('w1');
    expect((await day(15)).map((s) => s.id), ['s8']);
    expect(cache.showingCopy.value, false);

    online = false;
    WorkspaceService.instance.clear();
    await load();
    expect(ProfileService.instance.organizationId, 'o1');
    expect(WorkspaceService.instance.workspaces.single.name, 'Traumatologia');
    expect((await WorkspaceService.instance.fetchMyRole('w1'))?.name, 'approver');
    expect((await day(16)).map((s) => s.id), ['s32'], reason: 'baixada el dia abans');
    expect(cache.showingCopy.value, true);

    await cache.clearPrivate();
    await expectLater(WorkspaceService.instance.fetchWorkspaces(), throwsA(anything));
  });
}
