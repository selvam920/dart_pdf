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

import 'dart:typed_data';

import 'gsub_parser.dart';

// The GPOS table: https://learn.microsoft.com/typography/opentype/spec/gpos
//
// Its header, script list, feature list, lookup headers, coverage and class
// definitions have the layout of their GSUB counterparts, whose parsers are
// reused. Lookups are read into [Lookup] objects whose subtables are the
// positioning subtables below, so they run through the same lookup loop.

/// A positioning adjustment, in font units.
class ValueRecord {
  const ValueRecord(
    this.xPlacement,
    this.yPlacement,
    this.xAdvance,
    this.yAdvance,
  );

  static const zero = ValueRecord(0, 0, 0, 0);

  final int xPlacement;
  final int yPlacement;
  final int xAdvance;
  final int yAdvance;

  bool get isZero =>
      xPlacement == 0 && yPlacement == 0 && xAdvance == 0 && yAdvance == 0;

  /// The size in bytes of a value record of [format].
  static int size(int format) {
    var count = 0;
    for (var bit = 0; bit < 8; bit++) {
      if (format & (1 << bit) != 0) {
        count++;
      }
    }
    return count * 2;
  }

  /// Device and variation adjustments are read past and ignored.
  static ValueRecord parse(ByteData data, int offset, int format) {
    if (format == 0) {
      return zero;
    }
    var pointer = offset;
    int read(int bit) {
      if (format & bit == 0) {
        return 0;
      }
      final value = data.getInt16(pointer);
      pointer += 2;
      return value;
    }

    return ValueRecord(read(0x01), read(0x02), read(0x04), read(0x08));
  }
}

/// An attachment point, in font units.
class Anchor {
  const Anchor(this.x, this.y);

  final int x;
  final int y;

  /// Formats 2 and 3 add a contour point and device tables, which only refine
  /// the position for hinting and variations: x and y are used alone.
  static Anchor? parse(ByteData data, int offset, int anchorOffset) {
    if (anchorOffset == 0) {
      return null;
    }
    final start = offset + anchorOffset;
    return Anchor(data.getInt16(start + 2), data.getInt16(start + 4));
  }
}

/// Lookup type 1.
class SinglePos {
  SinglePos(this.coverage, this.values);

  final Coverage coverage;

  /// One value for every covered glyph (format 1), or one each (format 2).
  final List<ValueRecord> values;

  ValueRecord? valueFor(int coverageIndex) => values.length == 1
      ? values.first
      : coverageIndex < values.length
      ? values[coverageIndex]
      : null;

  static SinglePos parse(ByteData data, int offset) {
    final format = data.getUint16(offset);
    final coverage = Coverage.parse(data, offset + data.getUint16(offset + 2));
    final valueFormat = data.getUint16(offset + 4);
    if (format == 1) {
      return SinglePos(coverage, [
        ValueRecord.parse(data, offset + 6, valueFormat),
      ]);
    }
    final count = data.getUint16(offset + 6);
    final size = ValueRecord.size(valueFormat);
    return SinglePos(coverage, [
      for (var i = 0; i < count; i++)
        ValueRecord.parse(data, offset + 8 + i * size, valueFormat),
    ]);
  }
}

/// Lookup type 2.
class PairPos {
  PairPos(
    this.format,
    this.coverage,
    this.valueFormat2,
    this.pairSets,
    this.classDef1,
    this.classDef2,
    this.classRecords,
  );

  final int format;
  final Coverage coverage;

  /// Zero when the second glyph is not adjusted: it can then start a pair.
  final int valueFormat2;

  /// Format 1: for each covered first glyph, the second glyphs and values.
  final List<Map<int, (ValueRecord, ValueRecord)>>? pairSets;

  /// Format 2: the values of each pair of classes.
  final ClassDef? classDef1;
  final ClassDef? classDef2;
  final List<List<(ValueRecord, ValueRecord)>>? classRecords;

  static PairPos parse(ByteData data, int offset) {
    final format = data.getUint16(offset);
    final coverage = Coverage.parse(data, offset + data.getUint16(offset + 2));
    final valueFormat1 = data.getUint16(offset + 4);
    final valueFormat2 = data.getUint16(offset + 6);
    final size1 = ValueRecord.size(valueFormat1);
    final size2 = ValueRecord.size(valueFormat2);

    if (format == 1) {
      final count = data.getUint16(offset + 8);
      final pairSets = <Map<int, (ValueRecord, ValueRecord)>>[];
      for (var i = 0; i < count; i++) {
        final setOffset = offset + data.getUint16(offset + 10 + i * 2);
        final pairs = <int, (ValueRecord, ValueRecord)>{};
        final pairCount = data.getUint16(setOffset);
        var record = setOffset + 2;
        for (var j = 0; j < pairCount; j++) {
          final second = data.getUint16(record);
          pairs[second] = (
            ValueRecord.parse(data, record + 2, valueFormat1),
            ValueRecord.parse(data, record + 2 + size1, valueFormat2),
          );
          record += 2 + size1 + size2;
        }
        pairSets.add(pairs);
      }
      return PairPos(
        format,
        coverage,
        valueFormat2,
        pairSets,
        null,
        null,
        null,
      );
    }

    final classDef1 = ClassDef.parse(data, offset + data.getUint16(offset + 8));
    final classDef2 = ClassDef.parse(
      data,
      offset + data.getUint16(offset + 10),
    );
    final class1Count = data.getUint16(offset + 12);
    final class2Count = data.getUint16(offset + 14);
    var record = offset + 16;
    final classRecords = <List<(ValueRecord, ValueRecord)>>[];
    for (var i = 0; i < class1Count; i++) {
      final row = <(ValueRecord, ValueRecord)>[];
      for (var j = 0; j < class2Count; j++) {
        row.add((
          ValueRecord.parse(data, record, valueFormat1),
          ValueRecord.parse(data, record + size1, valueFormat2),
        ));
        record += size1 + size2;
      }
      classRecords.add(row);
    }
    return PairPos(
      format,
      coverage,
      valueFormat2,
      null,
      classDef1,
      classDef2,
      classRecords,
    );
  }
}

/// Lookup type 3.
class CursivePos {
  CursivePos(this.coverage, this.entryExits);

  final Coverage coverage;

  /// The entry and exit anchors of each covered glyph.
  final List<(Anchor?, Anchor?)> entryExits;

  static CursivePos parse(ByteData data, int offset) {
    final coverage = Coverage.parse(data, offset + data.getUint16(offset + 2));
    final count = data.getUint16(offset + 4);
    return CursivePos(coverage, [
      for (var i = 0; i < count; i++)
        (
          Anchor.parse(data, offset, data.getUint16(offset + 6 + i * 4)),
          Anchor.parse(data, offset, data.getUint16(offset + 8 + i * 4)),
        ),
    ]);
  }
}

/// Lookup types 4 (mark to base) and 6 (mark to mark), which share a layout:
/// marks with their class and anchor, and the anchor of each class on the
/// glyphs they attach to.
class MarkAttachPos {
  MarkAttachPos(this.markCoverage, this.baseCoverage, this.marks, this.bases);

  final Coverage markCoverage;
  final Coverage baseCoverage;

  /// The class and anchor of each covered mark.
  final List<(int, Anchor?)> marks;

  /// The anchor of each mark class on each covered base, null when absent.
  final List<List<Anchor?>> bases;

  static MarkAttachPos parse(ByteData data, int offset) {
    final markCoverage = Coverage.parse(
      data,
      offset + data.getUint16(offset + 2),
    );
    final baseCoverage = Coverage.parse(
      data,
      offset + data.getUint16(offset + 4),
    );
    final classCount = data.getUint16(offset + 6);
    final markArray = offset + data.getUint16(offset + 8);
    final baseArray = offset + data.getUint16(offset + 10);

    final markCount = data.getUint16(markArray);
    final marks = [
      for (var i = 0; i < markCount; i++)
        (
          data.getUint16(markArray + 2 + i * 4),
          Anchor.parse(data, markArray, data.getUint16(markArray + 4 + i * 4)),
        ),
    ];

    final baseCount = data.getUint16(baseArray);
    final bases = [
      for (var i = 0; i < baseCount; i++)
        [
          for (var c = 0; c < classCount; c++)
            Anchor.parse(
              data,
              baseArray,
              data.getUint16(baseArray + 2 + (i * classCount + c) * 2),
            ),
        ],
    ];
    return MarkAttachPos(markCoverage, baseCoverage, marks, bases);
  }
}

/// The GPOS table of a font.
class GposTable {
  GposTable(this.scriptList, this.featureList, this.lookups);

  final ScriptList scriptList;
  final FeatureList featureList;
  final List<Lookup> lookups;

  static GposTable parse(ByteData data, int start) {
    final header = GsubHeader.parse(data, start);
    final lookupList = header.lookupListOffset;
    final count = data.getUint16(lookupList);
    return GposTable(
      ScriptList.parse(data, header),
      FeatureList.parse(data, header),
      [
        for (var i = 0; i < count; i++)
          _parseLookup(
            data,
            lookupList + data.getUint16(lookupList + 2 + i * 2),
          )..index = i,
      ],
    );
  }

  static Lookup _parseLookup(ByteData data, int offset) {
    var type = data.getUint16(offset);
    final flags = LookupFlag.parse(data, offset + 1);
    final count = data.getUint16(offset + 4);
    final subTables = <dynamic>[];
    for (var i = 0; i < count; i++) {
      var subOffset = offset + data.getUint16(offset + 6 + i * 2);
      var subType = type;
      if (type == 9) {
        // Extension: the real subtable sits at a 32-bit offset.
        subType = data.getUint16(subOffset + 2);
        subOffset += data.getUint32(subOffset + 4);
      }
      final table = _parseSubTable(data, subOffset, subType);
      if (table != null) {
        subTables.add(table);
      }
      if (type == 9 && i == count - 1) {
        type = subType;
      }
    }
    final markFilteringSet = flags.flags['useMarkFilteringSet'] == true
        ? data.getUint16(offset + 6 + count * 2)
        : null;
    flags.markFilteringSet = markFilteringSet;
    return Lookup(
      type,
      flags,
      subTables.length,
      subTables,
      markFilteringSet,
      0,
    );
  }

  static dynamic _parseSubTable(ByteData data, int offset, int type) {
    try {
      switch (type) {
        case 1:
          return SinglePos.parse(data, offset);
        case 2:
          return PairPos.parse(data, offset);
        case 3:
          return CursivePos.parse(data, offset);
        case 4:
        case 6:
          return MarkAttachPos.parse(data, offset);
        case 7:
          return parseContextualSubstitution(data, offset);
        case 8:
          return ChainingContext.parse(data, offset);
      }
    } catch (_) {
      // A subtable that cannot be read is skipped, like an unknown type
      // (5, mark to ligature, is not supported).
    }
    return null;
  }
}
