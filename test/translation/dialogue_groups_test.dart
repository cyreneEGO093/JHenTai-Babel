// SPDX-License-Identifier: GPL-3.0-only
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/translation/dialogue_groups.dart';
import 'package:jhentai/src/translation/translation_models.dart';
import 'package:jhentai/src/translation/reader_translation_controller.dart';
import 'package:jhentai/src/translation/translation_settings.dart';

TranslationBubble piece(
        String text, double left, double top, double right, double bottom) =>
    TranslationBubble(text, text,
        Rect.fromLTRB(left / 1440, top / 700, right / 1440, bottom / 700));

void main() {
  test(
      'staggered vertical fragments and narrow columns form two distinct balloons',
      () {
    final source = [
      piece('A', 427, 57, 492, 247),
      piece('B', 434, 206, 489, 535),
      piece('C', 118, 41, 261, 419),
      piece('D', 165, 204, 260, 573),
    ];
    final grouped = groupDialogue(source);
    expect(grouped.map((b) => b.translated), ['A\nB', 'C\nD']);
    expect(grouped.last.bounds, piece('', 118, 41, 261, 573).bounds);
    expect(grouped[0].bounds.overlaps(grouped[1].bounds), isFalse);
    expect(source.length, 4);
  });

  test('overlapping narrow fragments on opposite margins keep API order', () {
    final grouped = groupDialogue([
      piece('A', 1256, 56, 1392, 451),
      piece('C', 21, 68, 162, 469),
      piece('B', 1322, 215, 1391, 670),
      piece('D', 21, 218, 88, 574),
    ]);
    expect(grouped.map((b) => b.translated), ['A\nB', 'C\nD']);
  });

  test('joins close aligned segments and bridges in either order', () {
    final a = piece('A', 100, 10, 160, 120),
        b = piece('B', 101, 122, 161, 216),
        c = piece('C', 101, 209, 161, 310);
    expect(groupDialogue([a, c, b]).single.translated, 'A\nC\nB');
    expect(
        groupDialogue(
            [piece('one', 12, 10, 150, 51), piece('two', 154, 11, 260, 52)]),
        hasLength(1));
    expect(groupDialogue([a, piece('B', 100, 145, 160, 215)]), hasLength(2));
    expect(groupDialogue([a, piece('B', 152, 112, 230, 195)]), hasLength(2));
    expect(groupDialogue([a, piece('B', 163, 170, 223, 235)]), hasLength(2));
  });

  test(
      'repeated lines only collapse at the same location; empty corner stays independent',
      () {
    final a = piece('A', 10, 10, 110, 110);
    final b = piece('A', 40, 72, 140, 162);
    final corner = piece('C', 116, 15, 134, 46);
    expect(groupDialogue([a, a, b, corner]).map((b) => b.translated),
        ['A\nA', 'C']);
    expect(groupDialogue([a, piece('B', 10, 10, 110, 110)]).single.translated,
        'A\nB');
  });

  test('page toggle preserves originals and has no effect on other pages', () {
    final c = ReaderTranslationController(
        pageCount: 2,
        loadImage: (_, __) async => throw StateError('no image needed'),
        ensureSettings: () async {},
        settings: () => const TranslationSettings());
    final parts = [piece('A', 10, 10, 110, 110), piece('B', 10, 80, 110, 160)];
    for (int i = 0; i < 2; i++) {
      c.page(i).bubbles = List.of(parts);
      c.page(i).original = List.of(parts);
    }
    expect(c.current.displayBubbles, hasLength(1));
    c.toggleNearby();
    expect(c.current.displayBubbles, hasLength(2));
    expect(c.page(1).displayBubbles, hasLength(1));
    c.toggleNearby();
    c.changeBounds(0, 1, const Rect.fromLTWH(.7, .8, .1, .1));
    expect(c.current.displayBubbles, hasLength(2));
    c.resetBounds();
    expect(c.current.displayBubbles, hasLength(1));
    expect(c.current.bubbles, parts);
    c.dispose();
  });
}
