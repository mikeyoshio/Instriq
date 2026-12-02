import 'package:flutter_test/flutter_test.dart';
import 'package:instriq/models/reading.dart';

/// "Llegit i entès" (schema_v77): la regla que decideix si una confirmació
/// encara val ha de ser la mateixa que `_reading_state` al SQL. Una versió
/// nova marcada com a canvi menor no puja la versió mínima, per això una
/// confirmació d'una versió anterior pot continuar valent.
void main() {
  test('sense confirmar és pendent', () {
    expect(readingStateOf(null, 1), ReadingState.pending);
  });

  test('confirmada la versió mínima o una de posterior és correcta', () {
    expect(readingStateOf(3, 3), ReadingState.ok);
    expect(readingStateOf(4, 3), ReadingState.ok);
  });

  test('confirmada una versió anterior a un canvi important és antiga', () {
    expect(readingStateOf(2, 3), ReadingState.outdated);
  });
}
