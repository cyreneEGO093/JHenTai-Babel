// SPDX-License-Identifier: GPL-3.0-only
import 'dart:io';
import 'dart:ui' as ui;
import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/translation/translation_export.dart';
import 'package:jhentai/src/translation/translation_layout.dart';
import 'package:jhentai/src/translation/translation_models.dart';
import 'package:jhentai/src/translation/translation_settings.dart';

const bubble = TranslationBubble('原文', 'ABC', Rect.fromLTWH(.3, .3, .4, .4),
    background: 0xff151c33);
const config = TranslationSettings(opacity: 1);

void main() {
  testWidgets(
      'longer dialogue wraps and shrinks inside its mask; dark panels use white text',
      (tester) async {
    final small = DialogueLayout(bubble, const Size(90, 60), config);
    final long = DialogueLayout(
        TranslationBubble('original', 'ABC DEF GHI ' * 12, bubble.bounds),
        const Size(90, 60),
        config);
    expect(small.style.color, Colors.white);
    expect(long.style.color, Colors.black);
    expect(long.style.fontSize, lessThan(small.style.fontSize!));
    final p = TextPainter(
        text: TextSpan(text: 'ABC DEF GHI ' * 12, style: long.style),
        textDirection: long.direction)
      ..layout(maxWidth: 90 - 2 * long.padding);
    expect(p.height, lessThanOrEqualTo(60 - 2 * long.padding));
    p.dispose();
  });
  testWidgets(
      'exported page numbers, pixel placement, clean cancellation, no source edits',
      (tester) async {
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('babel-export-test-');
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawColor(Colors.white, BlendMode.src);
      final picture = recorder.endRecording();
      final frame = await picture.toImage(320, 480);
      picture.dispose();
      final loaded = <int>[];
      var saves = 0;
      Future<bool> run(CancelToken token, {bool stop = false}) =>
          exportTranslatedBook(
              pages: {
                7: [bubble],
                2: [bubble]
              },
              load: (index, _) async {
                loaded.add(index);
                if (stop) {
                  token.cancel();
                }
                return frame.clone();
              },
              settings: config,
              token: token,
              temp: dir,
              progress: (_, __) {},
              save: (file) async {
                saves++;
                final archive = ZipDecoder()
                    .decodeBytes(await file.readAsBytes(), verify: true);
                expect(archive.files.map((f) => f.name),
                    ['000003.png', '000008.png']);
                final codec =
                    await ui.instantiateImageCodec(archive.files.first.content);
                final out = (await codec.getNextFrame()).image;
                final bytes = (await out.toByteData())!;
                int pixel(int x, int y) => bytes.getUint32((y * 320 + x) * 4);
                expect(pixel(5, 5), 0xffffffff);
                expect(pixel(115, 170), 0x151c33ff);
                expect(
                    (await frame.toByteData())!
                        .getUint32((170 * 320 + 115) * 4),
                    0xffffffff);
                out.dispose();
                codec.dispose();
                return true;
              });
      try {
        expect(await run(CancelToken()), isTrue);
        expect(loaded, [2, 7]);
        expect(await run(CancelToken(), stop: true), isFalse);
        expect(loaded, [2, 7, 2]);
        expect(saves, 1);
        expect(dir.listSync(), isEmpty);
      } finally {
        frame.dispose();
        await dir.delete(recursive: true);
      }
    });
  });
}
