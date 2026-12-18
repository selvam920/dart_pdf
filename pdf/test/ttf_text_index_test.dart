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

import 'dart:convert';
import 'dart:io';

import 'package:pdf/pdf.dart';
import 'package:test/test.dart';

void main() {
  test('TTF text reuses glyph CIDs across repeated runs', () {
    final bytes = File('open-sans.ttf').readAsBytesSync();
    final font = PdfTtfFont(PdfDocument(), bytes.buffer.asByteData());
    expect(font.font.unicode, isTrue);

    // The CIDs index unicodeCMap.cmap, which holds glyph indexes so shaped
    // text can address glyphs no codepoint maps to.
    final a = font.font.charToGlyphIndexMap[0x41]!;
    final b = font.font.charToGlyphIndexMap[0x42]!;
    final c = font.font.charToGlyphIndexMap[0x43]!;

    final first = PdfStream();
    font.putText(first, 'ABBA');
    expect(latin1.decode(first.output()), '<0001000200020001>');
    expect(font.unicodeCMap.cmap, [0, a, b]);
    expect(font.unicodeCMap.unicode, {
      1: [0x41],
      2: [0x42],
    });

    final second = PdfStream();
    font.putText(second, 'BA');
    expect(latin1.decode(second.output()), '<00020001>');
    expect(font.unicodeCMap.cmap.length, 3);

    // Direct append to the public cmap should remain compatible.
    font.unicodeCMap.cmap.add(c);
    final third = PdfStream();
    font.putText(third, 'C');
    expect(latin1.decode(third.output()), '<0003>');
    expect(font.unicodeCMap.cmap.length, 4);
  });

  test('TTF text rejects CIDs beyond the two-byte range', () {
    final bytes = File('open-sans.ttf').readAsBytesSync();
    final font = PdfTtfFont(PdfDocument(), bytes.buffer.asByteData());

    // CID 0 is reserved, so 0xffff more entries fill CIDs 1..0xffff. A font
    // has fewer glyphs than that, so fill the public cmap directly with
    // values no text below maps to.
    font.unicodeCMap.cmap.addAll(List.generate(0xffff, (i) => 0x100000 + i));
    expect(font.unicodeCMap.cmap.length, 0x10000);

    expect(() => font.putText(PdfStream(), 'A'), throwsStateError);
    // The rejected glyph must not leave a dangling cmap entry.
    expect(font.unicodeCMap.cmap.length, 0x10000);
  });
}
