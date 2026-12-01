import 'dart:typed_data';

/// Treu les metadades d'una foto JPEG abans de pujar-la (GPS, model de
/// càmera, data, XMP, IPTC): Google Play "Seguretat de les dades" no declara
/// ubicació. `image_picker` reescala però copia l'EXIF sencer, GPS inclòs.
/// Només es conserva l'orientació (si no, les fotos verticals sortirien
/// girades), reescrita en un EXIF mínim nou. Qualsevol altre format o un
/// JPEG que no s'entengui es retorna tal qual.
// ponytail: només JPEG; image_picker en reescalar sempre en dona. Si algun dia
// es pugen PNG/HEIC amb metadades, caldrà tractar-los aquí.
Uint8List stripExif(Uint8List b) {
  if (b.length < 4 || b[0] != 0xFF || b[1] != 0xD8) return b;
  final kept = <Uint8List>[];
  int? orientation;
  var i = 2;
  while (i + 4 <= b.length && b[i] == 0xFF) {
    final marker = b[i + 1];
    if (marker == 0xDA) break; // inici de les dades d'imatge
    final end = i + 2 + ((b[i + 2] << 8) | b[i + 3]);
    if (end > b.length) return b;
    if (marker == 0xE1) {
      orientation ??= _orientationOf(b, i + 4, end); // APP1: EXIF o XMP, fora
    } else if (marker != 0xED) {
      kept.add(Uint8List.sublistView(b, i, end)); // APP13 (IPTC) fora
    }
    i = end;
  }
  if (i + 1 >= b.length || b[i] != 0xFF || b[i + 1] != 0xDA) return b;
  final out = BytesBuilder(copy: false)..add(const [0xFF, 0xD8]);
  if (orientation != null && orientation >= 1 && orientation <= 8) {
    out.add(_minimalExif(orientation));
  }
  for (final s in kept) {
    out.add(s);
  }
  out.add(Uint8List.sublistView(b, i));
  return out.toBytes();
}

int? _orientationOf(Uint8List b, int start, int end) {
  // "Exif\0\0" + capçalera TIFF + IFD0.
  if (end - start < 14 || String.fromCharCodes(b.sublist(start, start + 4)) != 'Exif') return null;
  final t = start + 6;
  final little = b[t] == 0x49; // "II"
  int u16(int o) => little ? b[o] | (b[o + 1] << 8) : (b[o] << 8) | b[o + 1];
  int u32(int o) => little
      ? b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24)
      : (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];
  final ifd = t + u32(t + 4);
  if (ifd + 2 > end) return null;
  final count = u16(ifd);
  for (var k = 0; k < count; k++) {
    final e = ifd + 2 + k * 12;
    if (e + 12 > end) return null;
    if (u16(e) == 0x0112) return u16(e + 8);
  }
  return null;
}

Uint8List _minimalExif(int orientation) => Uint8List.fromList([
      0xFF, 0xE1, 0x00, 0x22, // APP1, longitud 34
      0x45, 0x78, 0x69, 0x66, 0x00, 0x00, // "Exif\0\0"
      0x4D, 0x4D, 0x00, 0x2A, 0x00, 0x00, 0x00, 0x08, // TIFF big-endian, IFD0 a 8
      0x00, 0x01, // 1 entrada
      0x01, 0x12, 0x00, 0x03, 0x00, 0x00, 0x00, 0x01, 0x00, orientation, 0x00, 0x00,
      0x00, 0x00, 0x00, 0x00, // sense IFD següent
    ]);
