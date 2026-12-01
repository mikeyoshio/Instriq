import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:instriq/utils/strip_exif.dart';

/// JPEG mínim de mentida: SOI, APP1 EXIF (little-endian, orientació 6 i un
/// text "GPSLAT" fent de dada sensible), APP0, SOS amb dades i EOI.
Uint8List _fakeJpeg() {
  final tiff = <int>[
    0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00, // II, IFD0 a 8
    0x01, 0x00, // 1 entrada
    0x12, 0x01, 0x03, 0x00, 0x01, 0x00, 0x00, 0x00, 0x06, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00,
    ...'GPSLAT'.codeUnits,
  ];
  final app1 = [...'Exif'.codeUnits, 0, 0, ...tiff];
  return Uint8List.fromList([
    0xFF, 0xD8,
    0xFF, 0xE1, (app1.length + 2) >> 8, (app1.length + 2) & 0xFF, ...app1,
    0xFF, 0xE0, 0x00, 0x04, 0x4A, 0x46, // APP0 curt
    0xFF, 0xDA, 0x00, 0x02, 1, 2, 3, // SOS + dades
    0xFF, 0xD9,
  ]);
}

bool _contains(Uint8List b, String s) => String.fromCharCodes(b).contains(s);

void main() {
  test('treu les metadades i conserva l\'orientació i la imatge', () {
    final out = stripExif(_fakeJpeg());
    expect(_contains(_fakeJpeg(), 'GPSLAT'), isTrue);
    expect(_contains(out, 'GPSLAT'), isFalse);
    // EXIF mínim amb orientació 6 just després del SOI.
    expect(out.sublist(0, 4), [0xFF, 0xD8, 0xFF, 0xE1]);
    expect(out[4 + 2 + 6 + 8 + 2 + 9], 6);
    // APP0 i dades d'imatge intactes.
    expect(_contains(out, String.fromCharCodes([0xFF, 0xE0, 0x00, 0x04, 0x4A, 0x46])), isTrue);
    expect(out.sublist(out.length - 9), [0xFF, 0xDA, 0x00, 0x02, 1, 2, 3, 0xFF, 0xD9]);
  });

  test('no toca el que no és JPEG', () {
    final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]);
    expect(identical(stripExif(png), png), isTrue);
  });
}
