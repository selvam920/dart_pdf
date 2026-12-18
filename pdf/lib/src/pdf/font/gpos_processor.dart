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

import 'glyph_iterator.dart';
import 'gpos_parser.dart';
import 'gsub_parser.dart';
import 'ot_processor.dart';
import 'ttf_parser.dart';

/// Where a glyph is drawn, in font units: its advance, and its offset from
/// the pen position the advances of the glyphs before it reach.
class GlyphPosition {
  GlyphPosition(this.xAdvance) : fontAdvance = xAdvance;

  /// The advance from the font's metrics, before any positioning.
  final int fontAdvance;

  int xAdvance;
  int yAdvance = 0;
  int xOffset = 0;
  int yOffset = 0;

  /// The glyph this one is attached to, or -1.
  int _attachTo = -1;
  bool _cursive = false;

  @override
  String toString() =>
      'GlyphPosition(adv: $xAdvance, dx: $xOffset, dy: $yOffset)';
}

/// Applies GPOS lookups to a run of glyphs, left to right, the way HarfBuzz
/// does for horizontal text.
class GposProcessor extends OTProcessor {
  GposProcessor(TtfParser font, GlyphIterator glyphIterator, this.gpos)
    : positions = [
        for (final glyph in glyphIterator.glyphs)
          GlyphPosition(_advance(font, glyph.id)),
      ],
      super(font, glyphIterator);

  final GposTable gpos;

  /// One position for each glyph: GPOS never adds or removes glyphs.
  final List<GlyphPosition> positions;

  static int _advance(TtfParser font, int glyph) =>
      ((font.glyphInfoMap[glyph]?.advanceWidth ?? 0) * font.unitsPerEm).round();

  @override
  List<Lookup> lookupsForFeatures(
    List<String> stage,
    Map<String, FeatureRecord> features,
  ) {
    // A lookup shared by several features runs once: an adjustment applied
    // twice would move the glyph twice.
    final lookups = <int, Lookup>{};
    for (final tag in stage) {
      final feature = features[tag];
      if (feature == null) {
        continue;
      }
      for (final index in feature.feature.lookupListIndexes) {
        if (index < gpos.lookups.length) {
          lookups[index] = gpos.lookups[index]..feature = tag;
        }
      }
    }
    return lookups.values.toList()..sort((a, b) => a.index - b.index);
  }

  @override
  bool applyLookupList(List<LookupRecord> lookupRecords) {
    final options = glyphIterator.options;
    final glyphIndex = glyphIterator.index;
    for (final record in lookupRecords) {
      if (record.lookupListIndex >= gpos.lookups.length) {
        continue;
      }
      glyphIterator.reset(options, glyphIndex);
      glyphIterator.increment(record.sequenceIndex);
      final lookup = gpos.lookups[record.lookupListIndex];
      glyphIterator.reset(lookup.flags, glyphIterator.index);
      if (glyphIterator.index >= glyphIterator.glyphs.length) {
        continue;
      }
      for (final table in lookup.subTables) {
        if (applyLookup(lookup.lookupType, table)) {
          break;
        }
      }
    }
    glyphIterator.reset(options, glyphIndex);
    return true;
  }

  @override
  bool applyLookup(int lookupType, dynamic table) {
    switch (lookupType) {
      case 1:
        return _single(table as SinglePos);
      case 2:
        return _pair(table as PairPos);
      case 3:
        return _cursive(table as CursivePos);
      case 4:
        return _markToBase(table as MarkAttachPos);
      case 6:
        return _markToMark(table as MarkAttachPos);
      case 7:
      case 8:
        return doChainingSubstitution(table);
    }
    return false;
  }

  void _adjust(int index, ValueRecord value) {
    final position = positions[index];
    position
      ..xOffset += value.xPlacement
      ..yOffset += value.yPlacement
      ..xAdvance += value.xAdvance
      ..yAdvance += value.yAdvance;
  }

  bool _single(SinglePos table) {
    final index = getCoverageIndex(table.coverage);
    final value = index == -1 ? null : table.valueFor(index);
    if (value == null) {
      return false;
    }
    _adjust(glyphIterator.index, value);
    return true;
  }

  bool _pair(PairPos table) {
    final coverageIndex = getCoverageIndex(table.coverage);
    if (coverageIndex == -1) {
      return false;
    }
    final first = glyphIterator.index;
    final second = glyphIterator.peekIndex();
    if (second >= glyphIterator.glyphs.length) {
      return false;
    }
    final secondGlyph = glyphIterator.glyphs[second].id;

    (ValueRecord, ValueRecord)? values;
    if (table.format == 1) {
      final sets = table.pairSets!;
      if (coverageIndex < sets.length) {
        values = sets[coverageIndex][secondGlyph];
      }
    } else {
      final class1 = OTProcessor.getClassID(
        glyphIterator.cur.id,
        table.classDef1!,
      );
      final class2 = OTProcessor.getClassID(secondGlyph, table.classDef2!);
      final rows = table.classRecords!;
      if (class1 < rows.length && class2 < rows[class1].length) {
        values = rows[class1][class2];
      }
    }
    if (values == null) {
      return false;
    }

    _adjust(first, values.$1);
    _adjust(second, values.$2);
    if (table.valueFormat2 != 0) {
      // The second glyph was adjusted, so it does not start the next pair.
      glyphIterator.index = second;
    }
    return true;
  }

  bool _cursive(CursivePos table) {
    final entryIndex = getCoverageIndex(table.coverage);
    if (entryIndex == -1 || entryIndex >= table.entryExits.length) {
      return false;
    }
    final entry = table.entryExits[entryIndex].$1;
    if (entry == null) {
      return false;
    }

    final current = glyphIterator.index;
    final previous = glyphIterator.peekIndex(-1);
    if (previous < 0 || previous >= current) {
      return false;
    }
    final exitIndex = getCoverageIndex(
      table.coverage,
      glyphIterator.glyphs[previous].id,
    );
    if (exitIndex == -1 || exitIndex >= table.entryExits.length) {
      return false;
    }
    final exit = table.entryExits[exitIndex].$2;
    if (exit == null) {
      return false;
    }

    // Left to right: the previous glyph ends at its exit, this one starts at
    // its entry, and this one hangs from the previous one vertically.
    final before = positions[previous];
    final after = positions[current];
    before.xAdvance = exit.x + before.xOffset;
    final d = entry.x + after.xOffset;
    after
      ..xAdvance -= d
      ..xOffset -= d
      ..yOffset = exit.y - entry.y
      .._attachTo = previous
      .._cursive = true;
    return true;
  }

  bool _attachMark(MarkAttachPos table, int markIndex, int base) {
    final baseIndex = getCoverageIndex(
      table.baseCoverage,
      glyphIterator.glyphs[base].id,
    );
    if (markIndex >= table.marks.length ||
        baseIndex == -1 ||
        baseIndex >= table.bases.length) {
      return false;
    }
    final (markClass, markAnchor) = table.marks[markIndex];
    final anchors = table.bases[baseIndex];
    final baseAnchor = markClass < anchors.length ? anchors[markClass] : null;
    if (markAnchor == null || baseAnchor == null) {
      return false;
    }
    positions[glyphIterator.index]
      ..xOffset = baseAnchor.x - markAnchor.x
      ..yOffset = baseAnchor.y - markAnchor.y
      .._attachTo = base
      .._cursive = false;
    return true;
  }

  bool _markToBase(MarkAttachPos table) {
    final markIndex = getCoverageIndex(table.markCoverage);
    if (markIndex == -1) {
      return false;
    }
    // The base is the closest glyph before that is not a mark, whatever the
    // lookup flags say.
    var base = glyphIterator.index - 1;
    while (base >= 0 && glyphIterator.glyphs[base].isMark) {
      base--;
    }
    return base >= 0 && _attachMark(table, markIndex, base);
  }

  bool _markToMark(MarkAttachPos table) {
    final markIndex = getCoverageIndex(table.markCoverage);
    if (markIndex == -1) {
      return false;
    }
    // The previous glyph the lookup flags let through must be a mark.
    final previous = glyphIterator.peekIndex(-1);
    if (previous < 0 ||
        previous >= glyphIterator.index ||
        !glyphIterator.glyphs[previous].isMark) {
      return false;
    }
    return _attachMark(table, markIndex, previous);
  }

  /// Turn attachments into offsets from each glyph's own pen position.
  void finish() {
    final done = List<bool>.filled(positions.length, false);

    void propagate(int i) {
      if (done[i]) {
        return;
      }
      done[i] = true;
      final position = positions[i];
      final j = position._attachTo;
      if (j < 0 || j >= positions.length) {
        return;
      }
      propagate(j);
      final parent = positions[j];
      if (position._cursive) {
        position.yOffset += parent.yOffset;
        return;
      }
      position
        ..xOffset += parent.xOffset
        ..yOffset += parent.yOffset;
      // The mark is drawn from its own pen position, after the advances of
      // the glyphs from its base up to it.
      if (j < i) {
        for (var k = j; k < i; k++) {
          position
            ..xOffset -= positions[k].xAdvance
            ..yOffset -= positions[k].yAdvance;
        }
      } else {
        for (var k = i; k < j; k++) {
          position
            ..xOffset += positions[k].xAdvance
            ..yOffset += positions[k].yAdvance;
        }
      }
    }

    for (var i = 0; i < positions.length; i++) {
      propagate(i);
    }
  }
}

/// The features HarfBuzz applies to position Indic text.
const indicPositioningFeatures = [
  'abvm',
  'blwm',
  'dist',
  'kern',
  'mark',
  'mkmk',
  'curs',
];

/// Position [glyphs] with the GPOS [features] of [font].
List<GlyphPosition> positionGlyphs(
  TtfParser font,
  GposTable gpos,
  List<int> glyphs,
  Map<String, FeatureRecord> features,
) {
  final processor = GposProcessor(font, GlyphIterator(font, glyphs), gpos);
  processor.applyLookups(
    processor.lookupsForFeatures(indicPositioningFeatures, features),
  );
  processor.finish();
  return processor.positions;
}
