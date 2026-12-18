import 'dart:typed_data';

import 'gsub_parser.dart';

class GDEFParser {
  GDEFParser({required this.data, this.startPosition = 0}) {
    try {
      final base = startPosition;
      final glyphClassDefOffset = data.getUint16(base + 4);
      final markAttachClassDefOffset = data.getUint16(base + 10);
      glyphClassDef = glyphClassDefOffset != 0
          ? ClassDef.parse(data, base + glyphClassDefOffset)
          : null;
      attachList = null;
      ligCaretList = null;
      markAttachClassDef = markAttachClassDefOffset != 0
          ? ClassDef.parse(data, base + markAttachClassDefOffset)
          : null;

      // Version 1.2 adds the mark glyph sets that lookups filter marks with.
      final minorVersion = data.getUint16(base + 2);
      final markGlyphSetsOffset = minorVersion >= 2
          ? data.getUint16(base + 12)
          : 0;
      if (markGlyphSetsOffset != 0) {
        final sets = base + markGlyphSetsOffset;
        final count = data.getUint16(sets + 2);
        markGlyphSets = [
          for (var i = 0; i < count; i++)
            Coverage.parse(data, sets + data.getUint32(sets + 4 + i * 4)),
        ];
      }
    } catch (e, stack) {
      print('Error parsing GDEF table: $e');
      print(stack);
      rethrow;
    }
  }
  final ByteData data;
  final int startPosition;
  late ClassDef? glyphClassDef;
  late ClassDef? markAttachClassDef;

  /// The mark glyph sets, by index.
  List<Coverage> markGlyphSets = const [];

  /// Whether [glyph] belongs to mark glyph set [index].
  bool isInMarkGlyphSet(int index, int glyph) {
    if (index >= markGlyphSets.length) {
      return false;
    }
    final coverage = markGlyphSets[index];
    if (coverage.format == 1) {
      return coverage.glyphs?.contains(glyph) ?? false;
    }
    for (final range in coverage.rangeRecords ?? const <RangeRecord>[]) {
      if (range.start <= glyph && glyph <= range.end) {
        return true;
      }
    }
    return false;
  }

  dynamic attachList;
  dynamic ligCaretList;
}
