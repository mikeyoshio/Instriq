import 'package:flutter_test/flutter_test.dart';
import 'package:instriq/data/instruments_data.dart';
import 'package:instriq/data/perioperative_guides_data.dart';
import 'package:instriq/data/shared_instruments_data.dart';
import 'package:instriq/data/surgical_positions_data.dart';
import 'package:instriq/models/instrument.dart';

void main() {
  final ids = kInstruments.map((i) => i.id).toSet();

  test('catalog ids are unique', () => expect(ids.length, kInstruments.length));

  test('positions and guides only link to existing catalog items', () {
    final links = [
      for (final p in kSurgicalPositions) ...p.relatedItems,
      for (final g in kPerioperativeGuides) ...g.relatedItems,
    ];
    expect(links.where((id) => !ids.contains(id)), isEmpty);
  });

  test('shared instruments exist and are not listed under their own specialty', () {
    final byId = {for (final i in kInstruments) i.id: i};
    for (final MapEntry(key: specialty, value: shared) in kSharedInstruments.entries) {
      expect(shared.where((id) => byId[id] == null || byId[id]!.specialty == specialty), isEmpty);
    }
    final kelly = byId['pinza-kelly']!;
    expect(isInSpecialty(kelly, Specialty.veterinaria), isTrue);
    expect(isInSpecialty(kelly, Specialty.odontologia), isFalse);
    expect(specialtiesOf(kelly).first, kelly.specialty);
  });
}
