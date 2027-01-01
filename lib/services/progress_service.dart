import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/instruments_data.dart';
import '../models/instrument.dart';
import 'auth_service.dart';
import 'connectivity_service.dart';

/// Intervalos fijos (en días) de un Leitner de 5 cajas — repetición espaciada
/// simple (EPIC 8), no un algoritmo adaptativo tipo SM-2. Índice = caja - 1.
const List<int> kLeitnerIntervalsDays = [1, 3, 7, 14, 30];

/// Progresión pura de caja Leitner, extraída de [ProgressService.recordReviewResult]
/// para poder testearla sin depender de sesión/red: un acierto sube de caja
/// (tope en la última, sin RangeError); un fallo siempre vuelve a la 1.
int nextLeitnerBox(int currentBox, bool correct) =>
    correct ? (currentBox + 1).clamp(1, kLeitnerIntervalsDays.length) : 1;

/// La millor puntuació de cada qüestionari entre el servidor i l'aparell.
Map<String, int> mergeQuizScores(Map<String, int> server, Map<String, int> device) => {
      ...server,
      for (final e in device.entries)
        if (e.value > (server[e.key] ?? 0)) e.key: e.value,
    };

/// Estado de 3 valores para la ficha de catálogo (pendiente/en aprendizaje/
/// dominado), extraído de [ProgressService.learningStatusFor] por el mismo
/// motivo que [nextLeitnerBox]: lógica pura testeable sin depender de sesión
/// ni red. "Dominado" cubre tanto el marcado manual (`learned`) como haber
/// llegado a la última caja Leitner, para no exigir las dos cosas a la vez.
LearningStatus learningStatusFromState({required bool learned, required int box}) {
  if (learned) return LearningStatus.mastered;
  if (box >= kLeitnerIntervalsDays.length) return LearningStatus.mastered;
  if (box > 1) return LearningStatus.learning;
  return LearningStatus.pending;
}

/// Estado de aprendizaje de 3 valores pedido para la ficha de catálogo,
/// derivado de los datos ya existentes (ninguna columna nueva): "dominado"
/// cubre tanto el marcado manual (`learned`) como haber llegado a la última
/// caja Leitner, para no exigir las dos cosas a la vez.
enum LearningStatus { pending, learning, mastered }

/// Què ha canviat d'una fitxa. S'envien només aquestes columnes: marcar-la com
/// a apresa no ha de trepitjar la caixa de repàs que hi hagi al servidor.
enum _Change { learned, review }

class _LearningEntry {
  DateTime? learnedAt;
  int box;
  DateTime? nextReviewAt;

  _LearningEntry({this.learnedAt, this.box = 1, this.nextReviewAt});

  bool get learned => learnedAt != null;

  /// Mateixos noms que les columnes de `learning_progress`: serveix per a la
  /// fila del servidor i per a la còpia de l'aparell.
  factory _LearningEntry.fromRow(Map<String, dynamic> row) => _LearningEntry(
        learnedAt: DateTime.tryParse(row['learned_at'] as String? ?? ''),
        box: row['box'] as int? ?? 1,
        nextReviewAt: DateTime.tryParse(row['next_review_at'] as String? ?? ''),
      );

  Map<String, dynamic> toRow([_Change? only]) => {
        if (only != _Change.review) 'learned_at': learnedAt?.toUtc().toIso8601String(),
        if (only != _Change.learned) 'box': box,
        if (only != _Change.learned) 'next_review_at': nextReviewAt?.toUtc().toIso8601String(),
      };

  void copyFrom(_LearningEntry other, _Change what) {
    if (what == _Change.learned) {
      learnedAt = other.learnedAt;
    } else {
      box = other.box;
      nextReviewAt = other.nextReviewAt;
    }
  }
}

/// Progreso de aprendizaje (instrumentos marcados como aprendidos, mejores
/// puntuaciones de quiz, y programación de repetición espaciada). Backend
/// dual, calcado del criterio de todo el resto de la app:
///
/// - **Invitado** (sin sesión): igual que siempre, solo `shared_preferences`
///   — no regresiona una función que hoy funciona sin cuenta.
/// - **Con sesión**: `learning_progress` (Supabase) es la fuente de verdad,
///   cacheada en memoria (mismo patrón que [TrayService]/[GroupDocumentService]);
///   escritura directa por RLS, sin RPC — no es una acción sensible que
///   necesite auditoría (mismo criterio que `active_work_mode`).
///
/// Sense xarxa no es perd res: cada canvi es desa primer a l'aparell (una
/// còpia per persona) amb la llista del que falta enviar, i s'envia quan torna
/// la connexió o en tornar a obrir l'app -- ver [syncFromServer].
// ponytail: si la mateixa fitxa es canvia en dos aparells sense xarxa, guanya
// l'últim que s'envia; caldria una data de canvi per fila per afinar-ho.
///
/// Migración única: la primera vez que hay sesión y el servidor no tiene
/// filas pero sí había progreso local (invitado que crea/entra en una
/// cuenta), se sube una vez — ver [syncFromServer].
class ProgressService {
  ProgressService._();
  static final ProgressService instance = ProgressService._();

  static const _learnedKey = 'learned_ids';
  static const _quizScorePrefix = 'quiz_best_';

  SupabaseClient get _client => Supabase.instance.client;
  bool get _authenticated => AuthService.instance.currentUser != null;

  SharedPreferences? _prefs;
  Set<String> _localLearned = {};

  Map<String, _LearningEntry> _serverEntries = {};
  Map<String, int> _serverQuizScores = {};

  /// De qui és el que hi ha en memòria, i què li falta enviar.
  String? _userId;
  Map<_Change, Set<String>> _pending = _nothingPending();
  Set<String> _pendingQuiz = {};
  bool _pendingReset = false;
  Future<void>? _pushing;

  static Map<_Change, Set<String>> _nothingPending() => {for (final c in _Change.values) c: {}};

  bool get hasPending => _pendingReset || _pending.values.any((ids) => ids.isNotEmpty) || _pendingQuiz.isNotEmpty;

  static String _userKey(String userId) => 'progress_$userId';

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    _localLearned = (_prefs?.getStringList(_learnedKey) ?? []).toSet();
    ConnectivityService.instance.isOnline.addListener(() {
      if (ConnectivityService.instance.isOnline.value && _userId != null) unawaited(syncFromServer());
    });
  }

  void _loadSaved(String userId) {
    if (_userId == userId) return;
    clear();
    _userId = userId;
    final raw = _prefs?.getString(_userKey(userId));
    if (raw == null) return;
    try {
      final saved = jsonDecode(raw) as Map<String, dynamic>;
      _serverEntries = (saved['entries'] as Map<String, dynamic>)
          .map((id, row) => MapEntry(id, _LearningEntry.fromRow(row as Map<String, dynamic>)));
      _serverQuizScores = (saved['quiz'] as Map<String, dynamic>).map((k, v) => MapEntry(k, (v as num).toInt()));
      _pending = {
        for (final c in _Change.values) c: (saved['pending_${c.name}'] as List<dynamic>).cast<String>().toSet(),
      };
      _pendingQuiz = (saved['pending_quiz'] as List<dynamic>).cast<String>().toSet();
      _pendingReset = saved['pending_reset'] as bool;
    } catch (_) {
      // Còpia malmesa: es comença de zero i mana el servidor.
    }
  }

  Future<void> _save() async {
    final userId = _userId;
    if (userId == null) return;
    try {
      await _prefs?.setString(
          _userKey(userId),
          jsonEncode({
            'entries': _serverEntries.map((id, e) => MapEntry(id, e.toRow())),
            'quiz': _serverQuizScores,
            for (final c in _Change.values) 'pending_${c.name}': _pending[c]!.toList(),
            'pending_quiz': _pendingQuiz.toList(),
            'pending_reset': _pendingReset,
          }));
    } catch (_) {
      // Memòria de l'aparell plena: queda en memòria i s'intenta enviar igual.
    }
  }

  /// Desa el canvi a l'aparell i l'envia sense fer esperar la pantalla.
  Future<void> _changed() async {
    await _save();
    unawaited(_push());
  }

  /// Envia el que falta. Un sol enviament alhora; el que no arriba es queda
  /// pendent. Torna false si ha quedat res per enviar.
  Future<bool> _push() async {
    while (_pushing != null) {
      await _pushing;
    }
    if (!hasPending) return true;
    final done = Completer<void>();
    _pushing = done.future;
    final userId = _userId!;
    try {
      if (_pendingReset) {
        await _client.from('learning_progress').delete().eq('user_id', userId);
        await _client.from('profiles').update({'quiz_best_scores': <String, dynamic>{}}).eq('id', userId);
        if (_userId != userId) return false;
        _pendingReset = false;
      }
      for (final change in _Change.values) {
        if (_pending[change]!.isEmpty) continue;
        final sent = {for (final id in _pending[change]!) id: jsonEncode(_serverEntries[id]?.toRow(change))};
        await _client.from('learning_progress').upsert([
          for (final id in sent.keys)
            {
              'user_id': userId,
              'ref_type': 'catalog',
              'ref_id': id,
              ...(_serverEntries[id] ?? _LearningEntry()).toRow(change),
            },
        ], onConflict: 'user_id,ref_type,ref_id');
        if (_userId != userId) return false;
        // Si ha tornat a canviar mentre s'enviava, continua pendent.
        _pending[change]!.removeWhere((id) => sent[id] == jsonEncode(_serverEntries[id]?.toRow(change)));
      }
      if (_pendingQuiz.isNotEmpty) {
        // La columna és un sol mapa: es barreja amb el del servidor per no
        // esborrar les puntuacions fetes en un altre aparell.
        final sent = {for (final k in _pendingQuiz) k: _serverQuizScores[k] ?? 0};
        final merged = mergeQuizScores(await _fetchQuizScores(userId), sent);
        await _client.from('profiles').update({'quiz_best_scores': merged}).eq('id', userId);
        if (_userId != userId) return false;
        _pendingQuiz.removeWhere((k) => sent[k] == (_serverQuizScores[k] ?? 0));
      }
      await _save();
      return !hasPending;
    } catch (_) {
      await _save();
      return false; // Es tornarà a provar: res del que falta s'ha tret.
    } finally {
      _pushing = null;
      done.complete();
    }
  }

  Future<Map<String, int>> _fetchQuizScores(String userId) async {
    final row = await _client.from('profiles').select('quiz_best_scores').eq('id', userId).maybeSingle();
    return ((row?['quiz_best_scores'] as Map<String, dynamic>?) ?? const {})
        .map((k, v) => MapEntry(k, (v as num).toInt()));
  }

  /// Envia el que va quedar pendent i després carrega el progrés del
  /// servidor. Es crida en iniciar o reprendre la sessió (`main.dart`) i cada
  /// cop que torna la xarxa. Sense xarxa queda la còpia de l'aparell.
  Future<void> syncFromServer() async {
    final userId = AuthService.instance.currentUser?.id;
    if (userId == null) return;
    _loadSaved(userId);
    if (!await _push()) return;
    try {
      final rows = await _client.from('learning_progress').select().eq('user_id', userId);
      final quizScores = await _fetchQuizScores(userId);
      // Ha canviat de compte, o hi ha canvis nous fets mentre baixava.
      if (_userId != userId) return;
      final entries = <String, _LearningEntry>{
        for (final row in (rows as List<dynamic>).cast<Map<String, dynamic>>())
          // la UI actual només opera sobre catàleg
          if (row['ref_type'] == 'catalog') row['ref_id'] as String: _LearningEntry.fromRow(row),
      };
      for (final MapEntry(key: change, value: ids) in _pending.entries) {
        for (final id in ids) {
          entries.putIfAbsent(id, _LearningEntry.new).copyFrom(_serverEntries[id]!, change);
        }
      }

      // Migración única invitado -> primera sesión: si el servidor no tenía
      // filas todavía y había progreso local, se sube una vez para no
      // perder lo ya hecho como invitado.
      if (entries.isEmpty && !_pendingReset) {
        for (final id in _localLearned) {
          entries[id] = _LearningEntry(learnedAt: DateTime.now());
          _pending[_Change.learned]!.add(id);
        }
      }
      if (!_pendingReset) {
        _serverEntries = entries;
        _serverQuizScores =
            mergeQuizScores(quizScores, {for (final k in _pendingQuiz) k: _serverQuizScores[k] ?? 0});
      }
      await _changed();
    } catch (_) {
      // Sin bloquear el arranque si falla: se conserva el estado anterior.
    }
  }

  /// Al cerrar sesión: se vacía la memoria, las lecturas vuelven a caer en
  /// modo invitado (`shared_preferences`) hasta el próximo login. La còpia de
  /// l'aparell només es conserva si encara hi ha progrés per enviar.
  void clear() {
    final userId = _userId;
    if (userId != null && !hasPending) _prefs?.remove(_userKey(userId));
    _userId = null;
    _serverEntries = {};
    _serverQuizScores = {};
    _pending = _nothingPending();
    _pendingQuiz = {};
    _pendingReset = false;
  }

  bool isLearned(String id) {
    if (_authenticated) return _serverEntries[id]?.learned ?? false;
    return _localLearned.contains(id);
  }

  Future<void> toggleLearned(String id) async {
    if (_authenticated) {
      _loadSaved(AuthService.instance.currentUser!.id);
      final entry = _serverEntries.putIfAbsent(id, () => _LearningEntry());
      entry.learnedAt = entry.learned ? null : DateTime.now();
      _pending[_Change.learned]!.add(id);
      await _changed();
      return;
    }
    if (_localLearned.contains(id)) {
      _localLearned.remove(id);
    } else {
      _localLearned.add(id);
    }
    await _prefs?.setStringList(_learnedKey, _localLearned.toList());
  }

  int get learnedCount => _authenticated
      ? _serverEntries.values.where((e) => e.learned).length
      : _localLearned.length;

  int get totalCount => kInstruments.length;

  double get overallProgress => totalCount == 0 ? 0 : learnedCount / totalCount;

  int learnedCountForCategory(InstrumentCategory category) {
    if (_authenticated) {
      return kInstruments
          .where((i) => i.category == category && (_serverEntries[i.id]?.learned ?? false))
          .length;
    }
    return kInstruments.where((i) => i.category == category && _localLearned.contains(i.id)).length;
  }

  int totalCountForCategory(InstrumentCategory category) {
    return kInstruments.where((i) => i.category == category).length;
  }

  /// [scopeKey] agrupa la mejor puntuación -- `null` es el cuestionario
  /// general de catálogo (histórico, antes era `category?.name`). Un
  /// cuestionario de equipo (ver TeamQuizService/schema_v60_team_quizzes.sql)
  /// pasa `'team_quiz:<id>'`: ninguna otra parte del código necesita saber
  /// qué significa la clave, solo que es única por ámbito -- por eso ya no
  /// está tipado a [InstrumentCategory], que nunca fue más que una forma de
  /// generar esa clave.
  Future<void> saveQuizResult(String? scopeKey, int score, int total) async {
    final key = scopeKey ?? 'general';
    if (_authenticated) {
      _loadSaved(AuthService.instance.currentUser!.id);
      if (score <= (_serverQuizScores[key] ?? 0)) return;
      _serverQuizScores[key] = score;
      _pendingQuiz.add(key);
      await _changed();
      return;
    }
    final localKey = '$_quizScorePrefix$key';
    final best = _prefs?.getInt(localKey) ?? 0;
    if (score > best) {
      await _prefs?.setInt(localKey, score);
    }
  }

  int quizBestScore(String? scopeKey) {
    final key = scopeKey ?? 'general';
    if (_authenticated) return _serverQuizScores[key] ?? 0;
    return _prefs?.getInt('$_quizScorePrefix$key') ?? 0;
  }

  /// Caja Leitner actual de un instrumento (1-5, por defecto 1 si nunca se
  /// ha repasado) — EPIC 8 · Contextual Learning. Solo con sesión: la
  /// repetición espaciada exige estado de servidor (ver contexto del plan).
  int boxFor(String id) => _serverEntries[id]?.box ?? 1;

  LearningStatus learningStatusFor(String id) => learningStatusFromState(learned: isLearned(id), box: boxFor(id));

  DateTime? nextReviewAt(String id) => _serverEntries[id]?.nextReviewAt;

  /// Cuántos instrumentos tienen un repaso pendiente hoy o antes. `0` sin
  /// sesión (no hay programación de servidor que consultar en modo invitado).
  int dueCount() {
    if (!_authenticated) return 0;
    final now = DateTime.now();
    return _serverEntries.values.where((e) => e.nextReviewAt != null && !e.nextReviewAt!.isAfter(now)).length;
  }

  /// Registra el resultado de una sesión de repaso y reprograma la caja
  /// Leitner correspondiente. Requiere sesión — no-op si no hay usuario.
  Future<void> recordReviewResult(String id, bool correct) async {
    final userId = AuthService.instance.currentUser?.id;
    if (userId == null) return;
    _loadSaved(userId);
    final entry = _serverEntries.putIfAbsent(id, () => _LearningEntry());
    entry.box = nextLeitnerBox(entry.box, correct);
    entry.nextReviewAt = DateTime.now().add(Duration(days: kLeitnerIntervalsDays[entry.box - 1]));
    _pending[_Change.review]!.add(id);
    await _changed();
  }

  Future<void> resetProgress() async {
    if (_authenticated) {
      _loadSaved(AuthService.instance.currentUser!.id);
      _serverEntries = {};
      _serverQuizScores = {};
      _pending = _nothingPending();
      _pendingQuiz = {};
      _pendingReset = true;
      await _changed();
      // I també el de convidat: si no, tornaria a pujar en el pròxim inici.
    }
    _localLearned.clear();
    await _prefs?.setStringList(_learnedKey, []);
    for (final c in InstrumentCategory.values) {
      await _prefs?.remove('$_quizScorePrefix${c.name}');
    }
    await _prefs?.remove('${_quizScorePrefix}general');
  }
}
