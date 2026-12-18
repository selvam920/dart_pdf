import 'glyph_iterator.dart';
import 'gpos_processor.dart';
import 'gsub_parser.dart';
import 'ot_processor.dart';
import 'ttf_parser.dart';

/* Unicode-based Indic character categories */

/// Left-positioned (pre-base) matras that visually appear before the base
/// consonant but are stored after it in Unicode. These must be reordered.
///
/// The same set HarfBuzz reorders. The e-type signs of Telugu and Kannada are
/// not here: they attach above or after the base. Neither is the Oriya i-sign.
bool _isLeftMatra(int codepoint) {
  return codepoint == 0x093F || // Devanagari ि
      codepoint == 0x094E || // Devanagari prishthamatra
      codepoint == 0x09BF || // Bengali ি
      codepoint == 0x09C7 || // Bengali ে
      codepoint == 0x09C8 || // Bengali ৈ
      codepoint == 0x0A3F || // Gurmukhi ਿ
      codepoint == 0x0ABF || // Gujarati િ
      codepoint == 0x0B47 || // Oriya େ
      (codepoint >= 0x0BC6 && codepoint <= 0x0BC8) || // Tamil ெ ே ை
      (codepoint >= 0x0D46 && codepoint <= 0x0D48) || // Malayalam െ േ ൈ
      codepoint == 0x0DD9 || // Sinhala ෙ
      codepoint == 0x0DDB; // Sinhala ෛ
}

/// Two-part vowels, split into their canonical (NFD) parts so the left part
/// can be reordered and each part gets its own glyph.
///
/// Returns null when [codepoint] does not split.
List<int>? _decomposeCompoundVowel(int codepoint) {
  switch (codepoint) {
    // Bengali
    case 0x09CB:
      return const [0x09C7, 0x09BE]; // ো -> ে + া
    case 0x09CC:
      return const [0x09C7, 0x09D7]; // ৌ -> ে + ৗ
    // Oriya
    case 0x0B48:
      return const [0x0B47, 0x0B56]; // ୈ -> େ + ୖ
    case 0x0B4B:
      return const [0x0B47, 0x0B3E]; // ୋ -> େ + ା
    case 0x0B4C:
      return const [0x0B47, 0x0B57]; // ୌ -> େ + ୗ
    // Tamil
    case 0x0BCA:
      return const [0x0BC6, 0x0BBE]; // ொ -> ெ + ா
    case 0x0BCB:
      return const [0x0BC7, 0x0BBE]; // ோ -> ே + ா
    case 0x0BCC:
      return const [0x0BC6, 0x0BD7]; // ௌ -> ெ + ௗ
    // Telugu: the parts stay above and after the consonant.
    case 0x0C48:
      return const [0x0C46, 0x0C56]; // ై -> ె + ౖ
    // Kannada: the parts stay after the consonant.
    case 0x0CC0:
      return const [0x0CBF, 0x0CD5]; // ೀ -> ಿ + ೕ
    case 0x0CC7:
      return const [0x0CC6, 0x0CD5]; // ೇ -> ೆ + ೕ
    case 0x0CC8:
      return const [0x0CC6, 0x0CD6]; // ೈ -> ೆ + ೖ
    case 0x0CCA:
      return const [0x0CC6, 0x0CC2]; // ೊ -> ೆ + ೂ
    case 0x0CCB:
      return const [0x0CC6, 0x0CC2, 0x0CD5]; // ೋ -> ೆ + ೂ + ೕ
    // Malayalam
    case 0x0D4A:
      return const [0x0D46, 0x0D3E]; // ൊ -> െ + ാ
    case 0x0D4B:
      return const [0x0D47, 0x0D3E]; // ോ -> േ + ാ
    case 0x0D4C:
      return const [0x0D46, 0x0D57]; // ൌ -> െ + ൗ
    // Sinhala
    case 0x0DDA:
      return const [0x0DD9, 0x0DCA]; // ේ -> ෙ + ්
    case 0x0DDC:
      return const [0x0DD9, 0x0DCF]; // ො -> ෙ + ා
    case 0x0DDD:
      return const [0x0DD9, 0x0DCF, 0x0DCA]; // ෝ -> ෙ + ා + ්
    case 0x0DDE:
      return const [0x0DD9, 0x0DDF]; // ෞ -> ෙ + ෟ
  }
  return null;
}

/// Check if codepoint is a virama/halant/hasanta
bool _isVirama(int codepoint) {
  return codepoint == 0x094D || // Devanagari
      codepoint == 0x09CD || // Bengali
      codepoint == 0x0A4D || // Gurmukhi
      codepoint == 0x0ACD || // Gujarati
      codepoint == 0x0B4D || // Oriya
      codepoint == 0x0BCD || // Tamil
      codepoint == 0x0C4D || // Telugu
      codepoint == 0x0CCD || // Kannada
      codepoint == 0x0D4D || // Malayalam
      codepoint == 0x0DCA; // Sinhala
}

/// Check if codepoint is an Indic consonant
bool _isConsonant(int codepoint) {
  return (codepoint >= 0x0915 && codepoint <= 0x0939) || // Devanagari
      (codepoint >= 0x0958 && codepoint <= 0x0961) || // Devanagari extended
      (codepoint >= 0x0995 && codepoint <= 0x09B9) || // Bengali
      (codepoint >= 0x09DC && codepoint <= 0x09DF) || // Bengali extended
      codepoint == 0x09F0 ||
      codepoint == 0x09F1 || // Assamese RA, WA
      (codepoint >= 0x0A15 && codepoint <= 0x0A39) || // Gurmukhi
      (codepoint >= 0x0A59 && codepoint <= 0x0A5E) || // Gurmukhi extended
      (codepoint >= 0x0A95 && codepoint <= 0x0AB9) || // Gujarati
      (codepoint >= 0x0B15 && codepoint <= 0x0B39) || // Oriya
      (codepoint >= 0x0B5C && codepoint <= 0x0B5D) || // Oriya extended
      codepoint == 0x0B71 || // Oriya WA
      (codepoint >= 0x0B95 && codepoint <= 0x0BB9) || // Tamil
      (codepoint >= 0x0C15 && codepoint <= 0x0C39) || // Telugu
      (codepoint >= 0x0C58 && codepoint <= 0x0C5A) || // Telugu extended
      (codepoint >= 0x0C95 && codepoint <= 0x0CB9) || // Kannada
      (codepoint >= 0x0CDE && codepoint == 0x0CDE) || // Kannada FA
      (codepoint >= 0x0D15 && codepoint <= 0x0D39) || // Malayalam
      (codepoint >= 0x0D9A && codepoint <= 0x0DC6); // Sinhala
}

/// Check if codepoint is RA in a script whose fonts form a reph from a
/// leading RA + virama. Gurmukhi and Malayalam do not, and Telugu and Sinhala
/// only on request with a joiner.
bool _isRa(int codepoint) {
  return codepoint == 0x0930 || // Devanagari
      codepoint == 0x09B0 || // Bengali
      codepoint == 0x09F0 || // Assamese
      codepoint == 0x0AB0 || // Gujarati
      codepoint == 0x0B30 || // Oriya
      codepoint == 0x0CB0; // Kannada
}

bool _isJoiner(int codepoint) => codepoint == 0x200C || codepoint == 0x200D;

bool _isNukta(int codepoint) =>
    codepoint == 0x093C ||
    codepoint == 0x09BC ||
    codepoint == 0x0A3C ||
    codepoint == 0x0ABC ||
    codepoint == 0x0B3C ||
    codepoint == 0x0C3C ||
    codepoint == 0x0CBC;

/// A vowel sign, virama or length mark: a sign that belongs to the
/// consonant cluster before it.
bool _isDependentSign(int codepoint) {
  if (codepoint >= 0x0D80 && codepoint <= 0x0DFF) {
    return codepoint == 0x0DCA ||
        (codepoint >= 0x0DCF && codepoint <= 0x0DDF) ||
        codepoint == 0x0DF2 ||
        codepoint == 0x0DF3;
  }
  if (codepoint < 0x0900 || codepoint > 0x0D7F) {
    return false;
  }
  final offset = codepoint & 0x7F;
  return (offset >= 0x3E && offset <= 0x4F) ||
      (offset >= 0x55 && offset <= 0x57) ||
      offset == 0x62 ||
      offset == 0x63;
}

/// A syllable modifier (candrabindu, anusvara, visarga, Gurmukhi tippi, bindi
/// and addak): it ends the syllable, after the reph.
bool _isModifier(int codepoint) {
  if (codepoint >= 0x0D80 && codepoint <= 0x0DFF) {
    return codepoint == 0x0D82 || codepoint == 0x0D83;
  }
  if (codepoint < 0x0900 || codepoint > 0x0D7F) {
    return false;
  }
  final offset = codepoint & 0x7F;
  return (offset >= 0x00 && offset <= 0x03) ||
      codepoint == 0x0A70 ||
      codepoint == 0x0A71 ||
      (codepoint >= 0x0951 && codepoint <= 0x0954);
}

/// Telugu and Kannada vowel signs that HarfBuzz places right after the base
/// consonant, before the below-base forms of the consonants that follow it.
bool _isBeforeSubMatra(int codepoint) {
  // Telugu: all but the vocalic R signs.
  if ((codepoint >= 0x0C3E && codepoint <= 0x0C42) ||
      (codepoint >= 0x0C46 && codepoint <= 0x0C4C) ||
      codepoint == 0x0C55 ||
      codepoint == 0x0C56) {
    return true;
  }
  // Kannada: the right signs before vocalic R, and the top signs.
  return (codepoint >= 0x0CBE && codepoint <= 0x0CC2) ||
      codepoint == 0x0CC6 ||
      codepoint == 0x0CCC;
}

/// Bengali vowel signs on the right of the base, which the reph precedes.
bool _isBengaliRightMatra(int codepoint) =>
    codepoint == 0x09BE || codepoint == 0x09C0 || codepoint == 0x09D7;

/// Decompose two-part vowels and put each consonant syllable in the order its
/// glyphs are drawn: pre-base matras first, then the consonants, the other
/// signs and the reph where each script places it, and the modifiers.
///
/// This operates on codepoints, before glyph ID mapping. [formsReph] says
/// whether the font forms a reph at all.
/// The reordered codepoints of a word, with where the reph pairs (RA +
/// virama) and the Malayalam pre-base RA pairs (virama + RA) start in it.
class _Reordered {
  final codepoints = <int>[];
  final rephs = <int>[];
  final preBaseRas = <int>[];

  /// For each pre-base glyph, in order: how many consonants joined by a
  /// virama precede the base, the most the final reordering may move it past.
  final preBaseJoins = <int>[];
}

_Reordered _reorderCodepoints(List<int> codepoints, {bool formsReph = true}) {
  final input = <int>[];
  for (final cp in codepoints) {
    input.addAll(_decomposeCompoundVowel(cp) ?? [cp]);
  }

  final result = _Reordered();
  final out = result.codepoints;
  var i = 0;
  while (i < input.length) {
    if (!_isConsonant(input[i])) {
      out.add(input[i++]);
      continue;
    }

    // The consonants of the syllable, joined by viramas, each with a nukta.
    final start = i;
    var j = i + 1;
    if (j < input.length && _isNukta(input[j])) {
      j++;
    }
    while (j < input.length && _isVirama(input[j])) {
      var k = j + 1;
      if (k < input.length && _isJoiner(input[k])) {
        k++;
      }
      if (k >= input.length || !_isConsonant(input[k])) {
        break;
      }
      j = k + 1;
      if (j < input.length && _isNukta(input[j])) {
        j++;
      }
    }
    final clusterEnd = j;
    while (j < input.length &&
        (_isDependentSign(input[j]) || _isJoiner(input[j]))) {
      j++;
    }
    final signsEnd = j;
    while (j < input.length && _isModifier(input[j])) {
      j++;
    }

    _reorderSyllable(
      input.sublist(start, clusterEnd),
      input.sublist(clusterEnd, signsEnd),
      input.sublist(signsEnd, j),
      result,
      formsReph: formsReph,
    );
    i = j;
  }
  return result;
}

void _reorderSyllable(
  List<int> cluster,
  List<int> signs,
  List<int> modifiers,
  _Reordered result, {
  required bool formsReph,
}) {
  final out = result.codepoints;

  // A leading RA + virama before another consonant becomes the reph.
  final hasReph =
      formsReph &&
      cluster.length >= 3 &&
      _isRa(cluster[0]) &&
      _isVirama(cluster[1]) &&
      _isConsonant(cluster[2]);
  final reph = hasReph ? cluster.sublist(0, 2) : const <int>[];
  var body = hasReph ? cluster.sublist(2) : cluster;

  final left = signs.where(_isLeftMatra).toList();
  var rest = signs.where((cp) => !_isLeftMatra(cp)).toList();

  final first = body[0];
  var baseEnd = body.length > 1 && _isNukta(body[1]) ? 2 : 1;
  var preBaseRa = false;

  if ((first >= 0x0C00 && first <= 0x0CFF) && body.length > baseEnd) {
    // Telugu and Kannada: the consonants after the first take below- or
    // post-base forms, so the first is the base. The Kannada conjuncts KSSA
    // and JNYA are a base of their own.
    if (first >= 0x0C80 &&
        body.length >= 3 &&
        ((first == 0x0C95 && body[2] == 0x0CB7) ||
            (first == 0x0C9C && body[2] == 0x0C9E))) {
      baseEnd = 3;
    }
    final base = body.sublist(0, baseEnd);
    final subjoined = body.sublist(baseEnd);
    final finalVirama = <int>[];
    // A Kannada virama ending the syllable belongs to the base.
    if (first >= 0x0C80 &&
        subjoined.isNotEmpty &&
        rest.isNotEmpty &&
        _isVirama(rest.first)) {
      finalVirama.add(rest.removeAt(0));
    }
    final beforeSub = rest.where(_isBeforeSubMatra).toList();
    rest = rest.where((cp) => !_isBeforeSubMatra(cp)).toList();
    body = [...base, ...finalVirama, ...beforeSub, ...subjoined];
  } else if (first >= 0x0D00 && first <= 0x0D7F) {
    // Malayalam: a virama + RA after the first consonant takes its pre-base
    // form. It starts in front of the consonants; the final reordering moves
    // it after those the font leaves with a visible virama.
    for (var k = 1; k + 1 < body.length; k++) {
      if (_isVirama(body[k]) && body[k + 1] == 0x0D30) {
        body = [
          body[k],
          body[k + 1],
          ...body.sublist(0, k),
          ...body.sublist(k + 2),
        ];
        preBaseRa = true;
        break;
      }
    }
  }

  var joins = 0;
  for (var k = 0; k + 1 < body.length; k++) {
    if (_isVirama(body[k]) &&
        (_isConsonant(body[k + 1]) || _isJoiner(body[k + 1]))) {
      joins++;
    }
  }
  if (preBaseRa) {
    joins--; // The pre-base RA pair leads the body.
  }
  for (var k = 0; k < left.length; k++) {
    result.preBaseJoins.add(joins);
  }
  out.addAll(left);
  if (preBaseRa) {
    result.preBaseRas.add(out.length);
    result.preBaseJoins.add(joins);
  }

  if (reph.isEmpty) {
    out
      ..addAll(body)
      ..addAll(rest)
      ..addAll(modifiers);
    return;
  }

  if (cluster[0] == 0x0B30) {
    // Oriya: the reph follows the main consonant.
    out.addAll(body.sublist(0, baseEnd));
    result.rephs.add(out.length);
    out
      ..addAll(reph)
      ..addAll(body.sublist(baseEnd))
      ..addAll(rest)
      ..addAll(modifiers);
    return;
  }

  out.addAll(body);
  if (cluster[0] == 0x09B0 || cluster[0] == 0x09F0) {
    // Bengali: the reph comes before the vowel signs right of the base.
    final split = rest.indexWhere(_isBengaliRightMatra);
    final at = split == -1 ? rest.length : split;
    out.addAll(rest.sublist(0, at));
    result.rephs.add(out.length);
    out
      ..addAll(reph)
      ..addAll(rest.sublist(at));
  } else {
    // Devanagari, Gujarati and Kannada: after the vowel signs.
    out.addAll(rest);
    result.rephs.add(out.length);
    out.addAll(reph);
  }
  out.addAll(modifiers);
}

/// The virama of each language, whose glyph the final reordering looks for.
const _viramas = <String, int>{
  'hindi': 0x094D,
  'bengali': 0x09CD,
  'gurmukhi': 0x0A4D,
  'gujarati': 0x0ACD,
  'oriya': 0x0B4D,
  'tamil': 0x0BCD,
  'telugu': 0x0C4D,
  'kannada': 0x0CCD,
  'malayalam': 0x0D4D,
  'sinhala': 0x0DCA,
};

/// Move each pre-base glyph (matra or pre-base RA form) after the consonants
/// that kept a visible virama through the basic features, as HarfBuzz's final
/// reordering does: it goes right before the base, unless the font joined the
/// consonants before it into a conjunct or half forms.
List<int> _finalReorderPreBase(
  List<int> glyphs,
  Set<int> preBase,
  int virama,
  List<int> joins,
) {
  final out = List<int>.from(glyphs);
  final positions = [
    for (var m = 0; m < out.length; m++)
      if (preBase.contains(out[m])) m,
  ];
  for (var n = positions.length - 1; n >= 0; n--) {
    final m = positions[n];
    var limit = n < joins.length ? joins[n] : 0;
    var c = m + 1;
    while (limit-- > 0 && c + 2 < out.length && out[c + 1] == virama) {
      c += 2;
    }
    if (c > m + 1) {
      out.insert(c - 1, out.removeAt(m));
    }
  }
  return out;
}

/// The glyphs [feature] makes of [glyphs] alone.
List<int> _applyFeature(
  TtfParser font,
  Map<String, FeatureRecord> features,
  String feature,
  List<int> glyphs,
) {
  final ot = OTProcessor(font, GlyphIterator(font, glyphs));
  ot.applyLookups(ot.lookupsForFeatures([feature], features));
  return ot.glyphIterator.glyphs.map((g) => g.id).toList();
}

/* Legacy glyph-level reorder functions (called during shaping stages) */

List<int> initialReorder(List<int> glyphIndexes, String lang) {
  // Glyph-level reordering is now minimal since we handle reordering
  // at the codepoint level in _reorderCodepoints before glyph mapping.
  return glyphIndexes;
}

List<int> finalReorder(List<int> glyphIndexes, String lang) {
  return glyphIndexes;
}

String getLang(String fontName) {
  final name = fontName.toLowerCase();
  if (name.contains('tamil')) {
    return 'tamil';
  } else if (name.contains('devanagari') ||
      name.contains('hindi') ||
      name.contains('marathi') ||
      name.contains('nepali') ||
      name.contains('sanskrit')) {
    return 'hindi';
  } else if (name.contains('telugu')) {
    return 'telugu';
  } else if (name.contains('bengali') || name.contains('assamese')) {
    return 'bengali';
  } else if (name.contains('gujarati')) {
    return 'gujarati';
  } else if (name.contains('kannada')) {
    return 'kannada';
  } else if (name.contains('malayalam')) {
    return 'malayalam';
  } else if (name.contains('oriya') || name.contains('odia')) {
    return 'oriya';
  } else if (name.contains('gurmukhi') || name.contains('punjabi')) {
    return 'gurmukhi';
  } else if (name.contains('sinhala')) {
    return 'sinhala';
  }
  return '';
}

bool isIndicShaperSupported(String lang) {
  return [
    'tamil',
    'hindi',
    'telugu',
    'bengali',
    'gujarati',
    'kannada',
    'malayalam',
    'oriya',
    'gurmukhi',
    'sinhala',
  ].contains(lang);
}

var variationFeatures = ['rvrn'];
var directionalFeatures = {
  'ltr': ['ltra', 'ltrm'],
  'rtl': ['rtla', 'rtlm'],
};
var fractionalFeatures = ['frac', 'numr', 'dnom'];
var commonFeatures = ['rlig', 'mark', 'mkmk'];
var horizontalFeatures = ['calt', 'clig', 'liga', 'rclt', 'curs', 'kern'];

List<dynamic> setupStages() {
  final stages = <dynamic>[];
  stages.add([
    ...variationFeatures,
    ...directionalFeatures['ltr']!,
    ...fractionalFeatures,
  ]);
  stages.add(['locl', 'ccmp']);
  stages.add(initialReorder);
  stages.add(['nukt']);
  stages.add(['akhn']);
  // 'rphf' is applied to the reph pairs alone, see indicShaper.
  stages.add(['rkrf']);
  stages.add(['pref']);
  stages.add(['blwf']);
  stages.add(['abvf']);
  // Post-base forms before half forms: without per-glyph feature masks, this
  // is what keeps the consonant before a post-base form (Bengali ya-phala) as
  // the base instead of turning it into a half form.
  stages.add(['pstf']);
  stages.add(['half']);
  stages.add(['vatu']);
  stages.add(['cjct']);
  stages.add(['cfar']);
  stages.add(finalReorder);
  stages.add(
    {
      'pres',
      'abvs',
      'blws',
      'psts',
      'haln',
      'dist',
      'abvm',
      'blwm',
      'calt',
      'clig',
      ...commonFeatures,
      ...horizontalFeatures,
    }.toList(),
  );
  return stages;
}

/// OpenType script tags for each supported language, the Indic v2 tag first.
const _scriptTags = <String, List<String>>{
  'hindi': ['dev2', 'deva'],
  'bengali': ['bng2', 'beng'],
  'gurmukhi': ['gur2', 'guru'],
  'gujarati': ['gjr2', 'gujr'],
  'oriya': ['ory2', 'orya'],
  'tamil': ['tml2', 'taml'],
  'telugu': ['tel2', 'telu'],
  'kannada': ['knd2', 'knda'],
  'malayalam': ['mlm2', 'mlym'],
  'sinhala': ['sinh'],
};

/// The GSUB features of [font] for the script of [lang], by tag.
///
/// A font that covers several scripts, or both the old and the v2 Indic
/// specifications, has one feature record per script for the same tag, each
/// with its own lookups. They are picked through the script's language system
/// as a shaper does: its v2 tag, then its old tag, then `DFLT`. Without a match
/// every record is used, the last one of a tag winning.
Map<String, FeatureRecord> getFeatureMap(TtfParser font, [String lang = '']) =>
    featuresForScript(font.gsub!.scriptList, font.gsub!.featureList, lang);

/// The features of [lang]'s script in a GSUB or GPOS table, by tag, as
/// described for [getFeatureMap].
Map<String, FeatureRecord> featuresForScript(
  ScriptList scriptList,
  FeatureList featureList,
  String lang,
) {
  final records = featureList.featureRecords;

  LangSysTable? langSys;
  for (final tag in [...?_scriptTags[lang], 'DFLT']) {
    for (final script in scriptList.scriptRecords) {
      if (script.tag == tag) {
        langSys = script.scriptTable.defaultLangSys;
        break;
      }
    }
    if (langSys != null) {
      break;
    }
  }

  final features = <String, FeatureRecord>{};
  if (langSys == null) {
    for (final record in records) {
      features[record.featureTag] = record;
    }
    return features;
  }

  for (final index in [
    if (langSys.reqFeatureIndex != 0xFFFF) langSys.reqFeatureIndex,
    ...langSys.featureIndexes,
  ]) {
    if (index < records.length) {
      features.putIfAbsent(records[index].featureTag, () => records[index]);
    }
  }
  return features;
}

final _positionCache = Expando<Map<String, List<GlyphPosition>>>(
  'indicShaper.positions',
);
final _gposFeatureCache = Expando<Map<String, Map<String, FeatureRecord>>>(
  'indicShaper.gpos',
);

/// Where to draw [glyphs], shaped by [indicShaper] for the script of
/// [codepoints]: GPOS mark attachment, distances and kerning, in font units.
///
/// Null when the text is not in a supported Indic script or the font has no
/// GPOS table; the glyphs then use their advances unchanged. The returned
/// list is shared with the cache. Callers must not modify it.
List<GlyphPosition>? indicPositions(
  TtfParser font,
  List<int> glyphs,
  List<int> codepoints,
) {
  final lang = getLangForText(codepoints);
  final gpos = font.gpos;
  if (!isIndicShaperSupported(lang) || gpos == null || glyphs.isEmpty) {
    return null;
  }

  final cache = _positionCache[font] ??= <String, List<GlyphPosition>>{};
  final key = '$lang:${String.fromCharCodes(glyphs)}';
  final cached = cache[key];
  if (cached != null) {
    return cached;
  }

  final byLang = _gposFeatureCache[font] ??=
      <String, Map<String, FeatureRecord>>{};
  final features = byLang[lang] ??= featuresForScript(
    gpos.scriptList,
    gpos.featureList,
    lang,
  );
  final positions = positionGlyphs(font, gpos, glyphs, features);
  if (cache.length < _shapeCacheLimit) {
    cache[key] = positions;
  }
  return positions;
}

/// The Indic script a single codepoint belongs to, or an empty string when it
/// is not part of one of the supported scripts.
///
/// The ten supported scripts occupy one contiguous Unicode block each, from
/// Devanagari at U+0900 through Sinhala at U+0DFF.
String getLangFromCodepoint(int codepoint) {
  if (codepoint < 0x0900 || codepoint > 0x0DFF) {
    return '';
  }
  if (codepoint <= 0x097F) {
    return 'hindi'; // Devanagari
  }
  if (codepoint <= 0x09FF) {
    return 'bengali';
  }
  if (codepoint <= 0x0A7F) {
    return 'gurmukhi';
  }
  if (codepoint <= 0x0AFF) {
    return 'gujarati';
  }
  if (codepoint <= 0x0B7F) {
    return 'oriya';
  }
  if (codepoint <= 0x0BFF) {
    return 'tamil';
  }
  if (codepoint <= 0x0C7F) {
    return 'telugu';
  }
  if (codepoint <= 0x0CFF) {
    return 'kannada';
  }
  if (codepoint <= 0x0D7F) {
    return 'malayalam';
  }
  return 'sinhala';
}

/// The script of the first Indic character in [codepoints], or an empty
/// string when the text contains none.
String getLangForText(List<int> codepoints) {
  for (final codepoint in codepoints) {
    final lang = getLangFromCodepoint(codepoint);
    if (lang.isNotEmpty) {
      return lang;
    }
  }
  return '';
}

/// Per-font memos, held in an [Expando] so they are collected along with the
/// font rather than pinning it in a global map for the life of the isolate.
final _fontLangCache = Expando<String>('indicShaper.lang');
final _featureMapCache = Expando<Map<String, Map<String, FeatureRecord>>>(
  'indicShaper.features',
);
final _shapeCache = Expando<Map<String, List<int>>>('indicShaper.shaped');

/// The stage list is the same for every font and every run, so build it once
/// instead of rebuilding twenty entries per shaped string.
final List<dynamic> _stages = setupStages();

/// Upper bound on memoised results per font, so that a document made of
/// entirely distinct strings cannot grow the cache without limit.
const _shapeCacheLimit = 4096;

/// Shape [glyphIndexes] for an Indic script.
///
/// [codepoints] is the original text; when it is given the glyph indexes are
/// recomputed from it after reordering, so the result depends only on the text
/// and the font. That makes it safe to memoise, which matters because the
/// layout engine shapes every string at least twice — once to measure it in
/// `stringMetrics` and once to write it in `putText`.
///
/// The returned list is shared with the cache. Callers must not modify it.
List<int> indicShaper(
  List<int> glyphIndexes,
  TtfParser font, [
  List<int>? codepoints,
]) {
  // Pick the script from the text rather than from the font name. Latin runs
  // then skip the pipeline entirely instead of paying for twenty substitution
  // stages that cannot match, and Indic text is shaped correctly even in a
  // font whose name does not happen to mention the script.
  final lang = codepoints != null
      ? getLangForText(codepoints)
      : (_fontLangCache[font] ??= getLang(font.fontName));

  // Without a GSUB table there are no lookups to apply, and getFeatureMap
  // would dereference it.
  if (!isIndicShaperSupported(lang) || font.gsub == null) {
    return glyphIndexes;
  }

  final cache = _shapeCache[font] ??= <String, List<int>>{};
  // The two key spaces are tagged apart so a glyph-index key can never
  // collide with a codepoint key.
  final key = codepoints != null
      ? 'c${String.fromCharCodes(codepoints)}'
      : 'g${String.fromCharCodes(glyphIndexes)}';
  final cached = cache[key];
  if (cached != null) {
    return cached;
  }

  var glyphs = glyphIndexes;

  // If codepoints are provided, do Unicode-level reordering first,
  // then re-map to glyph IDs
  final byLang = _featureMapCache[font] ??=
      <String, Map<String, FeatureRecord>>{};
  final features = byLang[lang] ??= getFeatureMap(font, lang);

  // A pre-base matra that starts the word takes its 'init' form, as HarfBuzz
  // does. Words are shaped one at a time, so the word starts at glyph 0.
  int? initGlyph;
  // Glyphs the final reordering moves: pre-base matras and RA forms.
  final preBase = <int>{};
  var joins = const <int>[];
  if (codepoints != null) {
    final reordered = _reorderCodepoints(
      codepoints,
      formsReph: features.containsKey('rphf'),
    );
    final cps = reordered.codepoints;
    joins = reordered.preBaseJoins;
    glyphs = cps.map((cp) => font.charToGlyphIndexMap[cp] ?? 0).toList();
    for (var i = 0; i < cps.length; i++) {
      if (_isLeftMatra(cps[i])) {
        preBase.add(glyphs[i]);
      }
    }
    if (cps.isNotEmpty && _isLeftMatra(cps.first)) {
      initGlyph = glyphs.first;
    }

    // The reph and the Malayalam pre-base RA form only where the reordering
    // found them, not on every RA + virama of the word: a shaper masks these
    // features to those glyphs.
    final local = <int, String>{
      for (final i in reordered.rephs) i: 'rphf',
      for (final i in reordered.preBaseRas) i: 'pref',
    };
    for (final i in local.keys.toList()..sort((a, b) => b - a)) {
      final formed = _applyFeature(
        font,
        features,
        local[i]!,
        glyphs.sublist(i, i + 2),
      );
      if (formed.length == 1) {
        glyphs.replaceRange(i, i + 2, formed);
        if (local[i] == 'pref') {
          preBase.add(formed.first);
        }
      }
    }
  }

  final viramaGlyph = font.charToGlyphIndexMap[_viramas[lang]];
  for (final stage in _stages) {
    if (identical(stage, finalReorder)) {
      if (preBase.isNotEmpty && viramaGlyph != null) {
        glyphs = _finalReorderPreBase(glyphs, preBase, viramaGlyph, joins);
      }
      continue;
    }
    if (identical(stage, _stages.last) &&
        initGlyph != null &&
        glyphs.isNotEmpty &&
        glyphs.first == initGlyph) {
      final initial = _applyFeature(font, features, 'init', [initGlyph]);
      if (initial.length == 1) {
        glyphs = [initial.first, ...glyphs.skip(1)];
      }
    }
    if (stage is Function(List<int>, String)) {
      glyphs = stage(glyphs, lang);
    } else if (stage is List<String>) {
      if (lang == 'malayalam' && stage.contains('pref')) {
        continue; // Applied to the pre-base RA pairs above.
      }
      final ot = OTProcessor(font, GlyphIterator(font, glyphs));
      ot.applyLookups(ot.lookupsForFeatures(stage, features));
      glyphs = ot.glyphIterator.glyphs.map((g) => g.id).toList();
    }
  }

  if (cache.length < _shapeCacheLimit) {
    cache[key] = glyphs;
  }
  return glyphs;
}
