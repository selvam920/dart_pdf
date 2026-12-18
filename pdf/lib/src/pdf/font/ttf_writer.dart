/*
 * Copyright (C) 2017, David PHAM-VAN <dev.nfet.net@gmail.com>
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

import 'dart:math' as math;
import 'dart:typed_data';

import 'ttf_parser.dart';

/// Generate a TTF font copy with the minimal number of glyph to embed
/// into the PDF document
///
/// https://opentype.js.org/
/// https://github.com/HinTak/Font-Validator
class TtfWriter {
  /// Create a TrueType Writer object
  TtfWriter(this.ttf);

  /// Original TrueType file
  final TtfParser ttf;

  int _calcTableChecksum(ByteData table) {
    assert(table.lengthInBytes % 4 == 0);
    var sum = 0;
    for (var i = 0; i < table.lengthInBytes - 3; i += 4) {
      sum = (sum + table.getUint32(i)) & 0xffffffff;
    }
    return sum;
  }

  void _updateCompoundGlyph(TtfGlyphInfo glyph, Map<int, int?> compoundMap) {
    const arg1And2AreWords = 1;
    const weHaveAScale = 8;
    const moreComponents = 32;
    const weHaveAnXAndYScale = 64;
    const weHaveATwoByTwo = 128;

    var offset = 10;
    final bytes = glyph.data.buffer.asByteData(
      glyph.data.offsetInBytes,
      glyph.data.lengthInBytes,
    );
    var flags = moreComponents;

    while (flags & moreComponents != 0) {
      if (offset + 4 > bytes.lengthInBytes) {
        break;
      }
      flags = bytes.getUint16(offset);
      final glyphIndex = bytes.getUint16(offset + 2);
      final newIndex = compoundMap[glyphIndex];
      if (newIndex != null) {
        bytes.setUint16(offset + 2, newIndex);
      }
      offset += (flags & arg1And2AreWords != 0) ? 8 : 6;
      if (flags & weHaveAScale != 0) {
        offset += 2;
      } else if (flags & weHaveAnXAndYScale != 0) {
        offset += 4;
      } else if (flags & weHaveATwoByTwo != 0) {
        offset += 8;
      }
    }
  }

  int _wordAlign(int offset, [int align = 4]) {
    return offset + ((align - (offset % align)) % align);
  }

  /// Build a `(3, 1)` format 4 cmap subtable mapping Unicode codepoints to
  /// glyph indexes.
  ///
  /// A simple `/TrueType` font is resolved through this table, so a subset
  /// used on that path has to carry a real one. The CID path does not look at
  /// the cmap at all and keeps the placeholder built by [withChars].
  Uint8List _buildCmap31(Map<int, int> unicodeToGlyph) {
    // Collapse the mapping into segments of consecutive codepoints sharing a
    // single delta, which is what an idRangeOffset of 0 encodes.
    final codes = unicodeToGlyph.keys.where((c) => c <= 0xFFFF).toList()
      ..sort();
    final startCodes = <int>[];
    final endCodes = <int>[];
    final deltas = <int>[];

    for (final code in codes) {
      final delta = (unicodeToGlyph[code]! - code) & 0xFFFF;
      if (startCodes.isNotEmpty &&
          endCodes.last == code - 1 &&
          deltas.last == delta) {
        endCodes[endCodes.length - 1] = code;
        continue;
      }
      startCodes.add(code);
      endCodes.add(code);
      deltas.add(delta);
    }

    // The format requires a final segment terminating at 0xFFFF.
    startCodes.add(0xFFFF);
    endCodes.add(0xFFFF);
    deltas.add(1);

    final segCount = startCodes.length;
    final len = 16 + segCount * 8;
    final data = ByteData(len);

    var pot = 1;
    var entrySelector = 0;
    while (pot * 2 <= segCount) {
      pot *= 2;
      entrySelector++;
    }

    data.setUint16(0, 4); // format
    data.setUint16(2, len); // length
    data.setUint16(4, 0); // language
    data.setUint16(6, segCount * 2); // segCountX2
    data.setUint16(8, pot * 2); // searchRange
    data.setUint16(10, entrySelector);
    data.setUint16(12, segCount * 2 - pot * 2); // rangeShift

    for (var i = 0; i < segCount; i++) {
      data.setUint16(14 + i * 2, endCodes[i]);
      // 16 + segCount * 2 skips endCode[] and the reserved pad.
      data.setUint16(16 + segCount * 2 + i * 2, startCodes[i]);
      data.setUint16(16 + segCount * 4 + i * 2, deltas[i]);
      data.setUint16(16 + segCount * 6 + i * 2, 0); // idRangeOffset
    }

    return data.buffer.asUint8List();
  }

  /// Write this list of glyphs
  ///
  /// [unicodeToGlyph] maps a Unicode codepoint to one of the glyph indexes in
  /// [chars]. When it is given, the subset carries a real `(3, 1)` cmap built
  /// from it instead of the placeholder the CID path uses.
  Uint8List withChars(List<int> chars, {Map<int, int>? unicodeToGlyph}) {
    final tables = <String, Uint8List>{};
    final tablesLength = <String, int>{};

    // Create the glyphs table
    final glyphsMap = <int, TtfGlyphInfo>{};
    final charMap = <int, int>{};
    final compounds = <int, int>{};
    final visited = <int>{};

    for (final char in chars) {
      if (char == ttf.charToGlyphIndexMap[32]) {
        final glyph = TtfGlyphInfo(char, Uint8List(0), const <int>[]);
        glyphsMap[glyph.index] = glyph;
        charMap[char] = glyph.index;
        continue;
      }

      final glyphIndex = char;
      if (glyphIndex >= ttf.glyphOffsets.length) {
        assert(() {
          print('Glyph $glyphIndex not in the font ${ttf.fontName}');
          return true;
        }());
        continue;
      }

      void addGlyph(int glyphIndex) {
        // Marked before the components are visited, so shared or cyclic
        // references are decoded once and cannot recurse forever.
        if (!visited.add(glyphIndex)) {
          return;
        }
        if (glyphIndex < 0 || glyphIndex >= ttf.glyphOffsets.length) {
          throw FormatException('Compound glyph index $glyphIndex is invalid');
        }
        final glyph = ttf.readGlyph(glyphIndex).copy();
        for (final g in glyph.compounds) {
          compounds[g] = -1;
          addGlyph(g);
        }
        // Components first: this order decides the subset glyph ids.
        glyphsMap[glyph.index] = glyph;
      }

      charMap[char] = glyphIndex;
      addGlyph(glyphIndex);
    }

    final glyphsInfo = <TtfGlyphInfo>[];
    final usedGlyphs = <int>{};

    for (final char in chars) {
      final glyphsIndex = charMap[char];
      if (glyphsIndex != null) {
        final glyph = glyphsMap[glyphsIndex];
        if (glyph != null) {
          glyphsInfo.add(glyph);
        } else if (glyphsMap.isNotEmpty) {
          glyphsInfo.add(glyphsMap.values.first);
        } else {
          // The font has no glyph reachable for [char] AND every other glyph in the
          // subset has already been consumed, so `glyphsMap.values.first` would throw
          // `Bad state: No element`. Surface a clearer diagnostic that names the
          // offending codepoint — this is typically a font/charset mismatch
          // (e.g. Arabic Presentation Forms in a font with no Presentation glyphs).
          throw Exception(
            "Missing glyph for character '${String.fromCharCode(char)}' "
            '(U+${char.toRadixString(16).toUpperCase().padLeft(4, '0')}) '
            'in font ${ttf.fontName}. Use a font that includes this codepoint, '
            'or strip/normalize the character before passing it to the PDF.',
          );
        }
        // Several chars can share one glyph: look it up without consuming it,
        // so each of them gets its own entry and later CIDs do not shift.
        usedGlyphs.add(glyphsIndex);
      }
    }

    glyphsInfo.addAll(
      glyphsMap.values.where((glyph) => !usedGlyphs.contains(glyph.index)),
    );

    // Position in [glyphsInfo] is the glyph's index in the subset. Built once:
    // a linear search for every compound component scales quadratically on
    // complex fonts.
    final newIndexes = <int, int>{};
    for (var i = 0; i < glyphsInfo.length; i++) {
      newIndexes.putIfAbsent(glyphsInfo[i].index, () => i);
    }

    // Add compound glyphs
    for (final compound in compounds.keys) {
      final index = newIndexes[compound];
      if (index == null) {
        throw FormatException('Missing compound glyph $compound in subset');
      }
      compounds[compound] = index;
    }

    // update compound indices
    for (final glyph in glyphsInfo) {
      if (glyph.compounds.isNotEmpty) {
        _updateCompoundGlyph(glyph, compounds);
      }
    }

    var glyphsTableLength = 0;
    for (final glyph in glyphsInfo) {
      glyphsTableLength = _wordAlign(
        glyphsTableLength + glyph.data.lengthInBytes,
      );
    }
    var offset = 0;
    final glyphsTable = Uint8List(_wordAlign(glyphsTableLength));
    tables[TtfParser.glyf_table] = glyphsTable;
    tablesLength[TtfParser.glyf_table] = glyphsTableLength;

    // Loca
    if (ttf.indexToLocFormat == 0) {
      tables[TtfParser.loca_table] = Uint8List(
        _wordAlign((glyphsInfo.length + 1) * 2),
      ); // uint16
      tablesLength[TtfParser.loca_table] = (glyphsInfo.length + 1) * 2;
    } else {
      tables[TtfParser.loca_table] = Uint8List(
        _wordAlign((glyphsInfo.length + 1) * 4),
      ); // uint32
      tablesLength[TtfParser.loca_table] = (glyphsInfo.length + 1) * 4;
    }

    {
      final loca = tables[TtfParser.loca_table]!.buffer.asByteData();
      var index = 0;
      for (final glyph in glyphsInfo) {
        if (ttf.indexToLocFormat == 0) {
          loca.setUint16(index, offset ~/ 2);
          index += 2;
        } else {
          loca.setUint32(index, offset);
          index += 4;
        }
        glyphsTable.setAll(offset, glyph.data);
        offset = _wordAlign(offset + glyph.data.lengthInBytes);
      }
      if (ttf.indexToLocFormat == 0) {
        loca.setUint16(index, offset ~/ 2);
      } else {
        loca.setUint32(index, offset);
      }
    }

    // Copy some tables from the original file
    for (final tn in {
      TtfParser.head_table,
      TtfParser.maxp_table,
      TtfParser.hhea_table,
      TtfParser.os_2_table,
    }) {
      final start = ttf.tableOffsets[tn];
      if (start == null) {
        continue;
      }
      final len = ttf.tableSize[tn]!;
      final sourceLen = math.min(len, ttf.bytes.lengthInBytes - start);
      final dataView = ttf.bytes.buffer.asUint8List(
        ttf.bytes.offsetInBytes + start,
        sourceLen,
      );
      final data = Uint8List(_wordAlign(len));
      data.setRange(0, sourceLen, dataView);
      tables[tn] = data;
      tablesLength[tn] = len;
    }

    tables[TtfParser.head_table]!.buffer.asByteData().setUint32(
      8,
      0,
    ); // checkSumAdjustment
    tables[TtfParser.maxp_table]!.buffer.asByteData().setUint16(
      4,
      glyphsInfo.length,
    );
    tables[TtfParser.hhea_table]!.buffer.asByteData().setUint16(
      34,
      glyphsInfo.length,
    ); // numOfLongHorMetrics

    {
      // post Table
      final start = ttf.tableOffsets[TtfParser.post_table]!;
      final oldLen = ttf.tableSize[TtfParser.post_table]!;
      const len = 32;
      final sourceLen = math.min(oldLen, ttf.bytes.lengthInBytes - start);
      final data = Uint8List(_wordAlign(len));
      data.setRange(
        0,
        math.min(len, sourceLen),
        ttf.bytes.buffer.asUint8List(
          ttf.bytes.offsetInBytes + start,
          sourceLen,
        ),
      );
      data.buffer.asByteData().setUint32(0, 0x00030000); // Version 3.0 no names
      tables[TtfParser.post_table] = data;
      tablesLength[TtfParser.post_table] = len;
    }

    {
      // HMTX table
      final len = 4 * glyphsInfo.length;
      final hmtx = Uint8List(_wordAlign(len));
      final hmtxOffset = ttf.tableOffsets[TtfParser.hmtx_table]!;
      final hmtxData = hmtx.buffer.asByteData();
      final numOfLongHorMetrics = ttf.numOfLongHorMetrics;
      final defaultAdvanceWidth = ttf.bytes.getUint16(
        hmtxOffset + (numOfLongHorMetrics - 1) * 4,
      );
      var index = 0;
      for (final glyph in glyphsInfo) {
        final advanceWidth = glyph.index < numOfLongHorMetrics
            ? ttf.bytes.getUint16(hmtxOffset + glyph.index * 4)
            : defaultAdvanceWidth;
        final leftBearing = glyph.index < numOfLongHorMetrics
            ? ttf.bytes.getInt16(hmtxOffset + glyph.index * 4 + 2)
            : ttf.bytes.getInt16(
                hmtxOffset +
                    numOfLongHorMetrics * 4 +
                    (glyph.index - numOfLongHorMetrics) * 2,
              );
        hmtxData.setUint16(index, advanceWidth);
        hmtxData.setInt16(index + 2, leftBearing);
        index += 4;
      }
      tables[TtfParser.hmtx_table] = hmtx;
      tablesLength[TtfParser.hmtx_table] = len;
    }

    {
      // CMAP table
      if (unicodeToGlyph != null) {
        final mapped = <int, int>{};
        unicodeToGlyph.forEach((codepoint, glyph) {
          final index = newIndexes[glyph];
          if (index != null) {
            mapped[codepoint] = index;
          }
        });

        final subTable = _buildCmap31(mapped);
        final len = 12 + subTable.lengthInBytes;
        final cmap = Uint8List(_wordAlign(len));
        final cmapData = cmap.buffer.asByteData();
        cmapData.setUint16(0, 0); // Table version number
        cmapData.setUint16(2, 1); // Number of encoding tables that follow.
        cmapData.setUint16(4, 3); // Platform ID: Microsoft
        cmapData.setUint16(6, 1); // Platform-specific encoding ID: Unicode
        cmapData.setUint32(8, 12); // Offset from beginning of table
        cmap.setRange(12, 12 + subTable.lengthInBytes, subTable);

        tables[TtfParser.cmap_table] = cmap;
        tablesLength[TtfParser.cmap_table] = len;
      } else {
        const len = 40;
        final cmap = Uint8List(_wordAlign(len));
        final cmapData = cmap.buffer.asByteData();
        cmapData.setUint16(0, 0); // Table version number
        cmapData.setUint16(2, 1); // Number of encoding tables that follow.
        cmapData.setUint16(4, 3); // Platform ID
        cmapData.setUint16(6, 10); // Platform-specific encoding ID
        cmapData.setUint32(8, 12); // Offset from beginning of table
        cmapData.setUint16(12, 12); // Table format
        cmapData.setUint32(16, 28); // Table length
        cmapData.setUint32(20, 1); // Table language
        cmapData.setUint32(24, 1); // numGroups
        cmapData.setUint32(28, 32); // startCharCode
        cmapData.setUint32(32, chars.length + 31); // endCharCode
        cmapData.setUint32(36, 0); // startGlyphID

        tables[TtfParser.cmap_table] = cmap;
        tablesLength[TtfParser.cmap_table] = len;
      }
    }

    {
      // name table
      const len = 18;
      final nameBuf = Uint8List(_wordAlign(len));
      final nameData = nameBuf.buffer.asByteData();
      nameData.setUint16(0, 0); // Table version number 0
      nameData.setUint16(2, 0); // Count 0 -> no names
      nameData.setUint16(4, 6); // Storage Offset
      tables[TtfParser.name_table] = nameBuf;
      tablesLength[TtfParser.name_table] = len;
    }

    {
      final bytes = BytesBuilder();

      final numTables = tables.length;

      // Create the file header
      final start = ByteData(12 + numTables * 16);
      start.setUint32(0, 0x00010000);
      start.setUint16(4, numTables);
      // sfnt uses the largest power of two <= numTables, not the next one.
      var searchPower = 1;
      var entrySelector = 0;
      while (searchPower * 2 <= numTables) {
        searchPower *= 2;
        entrySelector++;
      }
      final searchRange = searchPower * 16;
      start.setUint16(6, searchRange);
      start.setUint16(8, entrySelector);
      start.setUint16(10, numTables * 16 - searchRange);

      // Create the table directory
      var count = 0;
      var offset = 12 + numTables * 16;
      var headOffset = 0;

      final tableKeys = [
        TtfParser.head_table,
        TtfParser.hhea_table,
        TtfParser.maxp_table,
        TtfParser.os_2_table,
        TtfParser.hmtx_table,
        TtfParser.cmap_table,
        TtfParser.loca_table,
        TtfParser.glyf_table,
        TtfParser.name_table,
        TtfParser.post_table,
      ];

      for (final name in tableKeys) {
        final data = tables[name]!;
        final runes = name.runes.toList();
        start.setUint8(12 + count * 16, runes[0]);
        start.setUint8(12 + count * 16 + 1, runes[1]);
        start.setUint8(12 + count * 16 + 2, runes[2]);
        start.setUint8(12 + count * 16 + 3, runes[3]);
        start.setUint32(
          12 + count * 16 + 4,
          _calcTableChecksum(data.buffer.asByteData()),
        ); // checkSum
        start.setUint32(12 + count * 16 + 8, offset); // offset
        start.setUint32(12 + count * 16 + 12, tablesLength[name]!); // length

        if (name == 'head') {
          headOffset = offset;
        }
        offset += data.lengthInBytes;
        count++;
      }
      bytes.add(start.buffer.asUint8List());

      for (final name in tableKeys) {
        final data = tables[name]!;
        bytes.add(data.buffer.asUint8List());
      }

      final output = bytes.toBytes();

      final crc = 0xB1B0AFBA - _calcTableChecksum(output.buffer.asByteData());
      output.buffer.asByteData().setUint32(
        headOffset + 8,
        crc & 0xffffffff,
      ); // checkSumAdjustment

      return output;
    }
  }
}
