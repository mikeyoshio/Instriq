/// "Llegit i entès" (schema_v77): estat de lectura d'una tècnica/protocol,
/// safata o targeta de preferència per a una persona.
///
/// `refType` és el mateix text que fa servir la resta de l'app i el SQL:
/// 'group_document', 'tray' o 'preference_card'.
enum ReadingState { ok, pending, outdated }

/// Mateixa regla que `_reading_state` al SQL: una confirmació val si és de la
/// darrera versió aprovada sense marcar com a canvi menor, o d'una posterior.
ReadingState readingStateOf(int? confirmedVersion, int minVersion) {
  if (confirmedVersion == null) return ReadingState.pending;
  return confirmedVersion >= minVersion ? ReadingState.ok : ReadingState.outdated;
}

ReadingState _stateFrom(String? value) => switch (value) {
      'ok' => ReadingState.ok,
      'outdated' => ReadingState.outdated,
      _ => ReadingState.pending,
    };

DateTime? _date(Object? v) => v == null ? null : DateTime.tryParse(v as String)?.toLocal();

/// Pregunta de comprensió (schema_v82). [correct] és null per a qui llegeix:
/// el servidor no li envia.
class ReadingQuestion {
  final String question;
  final List<String> options;
  final int? correct;

  const ReadingQuestion({required this.question, required this.options, this.correct});

  factory ReadingQuestion.fromJson(Map<String, dynamic> j) => ReadingQuestion(
        question: j['question'] as String,
        options: (j['options'] as List).cast<String>(),
        correct: j['correct'] as int?,
      );

  Map<String, dynamic> toJson() => {'question': question, 'options': options, 'correct': correct};
}

/// El servidor no ha confirmat la lectura: [questions] són les incorrectes,
/// des de 0.
class ReadingQuizWrong implements Exception {
  final Set<int> questions;

  const ReadingQuizWrong(this.questions);

  /// De `detail`, que les compta des d'1: «1,3».
  factory ReadingQuizWrong.fromDetail(Object? detail) =>
      ReadingQuizWrong({for (final m in RegExp(r'\d+').allMatches('$detail')) int.parse(m[0]!) - 1});
}

class PendingReading {
  final String refType;
  final String refId;
  final String title;
  final String? workspaceId;
  final DateTime? dueDate;

  /// Equip o pla d'acollida pel qual li toca (null si és assignació directa).
  final String? via;
  final ReadingState state;

  const PendingReading({
    required this.refType,
    required this.refId,
    required this.title,
    this.workspaceId,
    this.dueDate,
    this.via,
    required this.state,
  });

  factory PendingReading.fromRow(Map<String, dynamic> r) => PendingReading(
        refType: r['ref_type'] as String,
        refId: r['ref_id'] as String,
        title: (r['title'] as String?) ?? '',
        workspaceId: r['workspace_id'] as String?,
        dueDate: _date(r['due_date']),
        via: r['via'] as String?,
        state: _stateFrom(r['state'] as String?),
      );
}

class MyReadingState {
  final bool assigned;
  final int? confirmedVersion;
  final DateTime? confirmedAt;
  final int? publishedVersion;
  final ReadingState state;

  const MyReadingState({
    required this.assigned,
    this.confirmedVersion,
    this.confirmedAt,
    this.publishedVersion,
    required this.state,
  });

  factory MyReadingState.fromRow(Map<String, dynamic> r) => MyReadingState(
        assigned: r['assigned'] as bool? ?? false,
        confirmedVersion: r['confirmed_version'] as int?,
        confirmedAt: _date(r['confirmed_at']),
        publishedVersion: r['published_version'] as int?,
        state: _stateFrom(r['state'] as String?),
      );
}

class ReadingStatusRow {
  final String userId;
  final String displayName;
  final String? via;
  final DateTime? dueDate;
  final int? confirmedVersion;
  final DateTime? confirmedAt;
  final ReadingState state;

  /// Preguntes de comprensió encertades en confirmar; null si no n'hi havia.
  final int? quizTotal;

  const ReadingStatusRow({
    required this.userId,
    required this.displayName,
    this.via,
    this.dueDate,
    this.confirmedVersion,
    this.confirmedAt,
    required this.state,
    this.quizTotal,
  });

  factory ReadingStatusRow.fromRow(Map<String, dynamic> r) => ReadingStatusRow(
        userId: r['user_id'] as String,
        displayName: (r['display_name'] as String?) ?? '',
        via: r['via'] as String?,
        dueDate: _date(r['due_date']),
        confirmedVersion: r['confirmed_version'] as int?,
        confirmedAt: _date(r['confirmed_at']),
        state: _stateFrom(r['state'] as String?),
        quizTotal: r['quiz_total'] as int?,
      );
}

/// Un contingut que es pot llegir: tècnica/protocol, safata o targeta.
class ReadingRef {
  final String refType;
  final String refId;
  final String title;

  const ReadingRef({required this.refType, required this.refId, this.title = ''});

  String get key => '$refType:$refId';
}

class OnboardingPlan {
  final String id;
  final String name;
  final List<ReadingRef> items;

  const OnboardingPlan({required this.id, required this.name, required this.items});

  factory OnboardingPlan.fromRow(Map<String, dynamic> r) {
    final raw = ((r['onboarding_plan_items'] as List?) ?? const [])
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList()
      ..sort((a, b) => ((a['position'] as int?) ?? 0).compareTo((b['position'] as int?) ?? 0));
    return OnboardingPlan(
      id: r['id'] as String,
      name: (r['name'] as String?) ?? '',
      items: [for (final i in raw) ReadingRef(refType: i['ref_type'] as String, refId: i['ref_id'] as String)],
    );
  }
}

class OnboardingProgressRow {
  final String userId;
  final String displayName;
  final DateTime? dueDate;
  final int done;
  final int total;

  const OnboardingProgressRow({
    required this.userId,
    required this.displayName,
    this.dueDate,
    required this.done,
    required this.total,
  });

  factory OnboardingProgressRow.fromRow(Map<String, dynamic> r) => OnboardingProgressRow(
        userId: r['user_id'] as String,
        displayName: (r['display_name'] as String?) ?? '',
        dueDate: _date(r['due_date']),
        done: (r['done'] as int?) ?? 0,
        total: (r['total'] as int?) ?? 0,
      );
}
