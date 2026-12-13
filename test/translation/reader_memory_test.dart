// SPDX-License-Identifier: GPL-3.0-only
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/translation/reader_translation_cache.dart';
import 'package:jhentai/src/translation/reader_translation_controller.dart';
import 'package:jhentai/src/translation/translation_settings.dart';
import 'package:jhentai/src/translation/translation_client.dart';
import 'package:jhentai/src/translation/translation_models.dart';

class _Api extends TranslationClient {
  final hints = <String>[];
  @override
  Future<List<TranslationBubble>> image(
      String dataUrl, TranslationSettings settings,
      {ui.Rect? crop, CancelToken? cancelToken}) async {
    hints.add(settings.dialogueHints);
    return [
      TranslationBubble.fromResult(
          '桜木と花子 $count',
          '樱木和花子 $count',
          crop ?? const ui.Rect.fromLTWH(.1, .2, .3, .4),
          {'桜木': '樱木', '花子': '花子', 'Fake': '樱木', '木と': '伪造'})
    ];
  }

  int get count => hints.length;
}

void main() {
  const options = TranslationSettings(
      apiKey: 'synthetic-credential',
      imageBackend: 'vision',
      savePages: true,
      useContext: true,
      glossary: '花子 = 花子');
  test(
      'identity ignores display preferences and secrets, includes translation config',
      () {
    expect(
        translationIdentity(options),
        translationIdentity(TranslationSettings.fromJson(
            {...options.toJson(), 'opacity': .3})));
    expect(
        translationIdentity(options),
        isNot(translationIdentity(TranslationSettings.fromJson(
            {...options.toJson(), 'targetLang': 'French'}))));
    expect(jsonEncode(options.forDialogue('{"a":"transient"}').toJson()),
        isNot(contains('transient')));
    expect(const TranslationSettings().useContext, isFalse);
    expect(const TranslationSettings().savePages, isFalse);
  });
  test(
      'bad cache is a miss and a queued clear cannot be undone by stale writes',
      () async {
    final root = await Directory.systemTemp.createTemp('babel-reader-');
    addTearDown(() => root.delete(recursive: true));
    final cache = ReaderTranslationCache(root: root);
    final entry = StoredPage([], [], true);
    final old = ReaderTranslationCache.generation;
    await cache.write('k', entry, old);
    final file = root.listSync(recursive: true).whereType<File>().single;
    await file.writeAsString('{"v":1,"done":true,"boxes":[null]}');
    expect(await cache.read('k'), isNull);
    final clear = cache.clear();
    await cache.write('k', entry, old);
    await clear;
    expect(await cache.read('k'), isNull);
  });
  testWidgets(
      'prefetch bounded, dialogue and names use previous pages only, edited pages persist by work',
      (tester) async {
    await tester.runAsync(() async {
      final root = await Directory.systemTemp.createTemp('babel-reader-');
      final cache = ReaderTranslationCache(root: root);
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder)
          .drawColor(const ui.Color(0xff1d244c), ui.BlendMode.src);
      final picture = recorder.endRecording();
      final frame = await picture.toImage(100, 100);
      picture.dispose();
      final client = _Api();
      final loaded = <int>[];
      ReaderTranslationController open(String id,
              {TranslationSettings settings = options}) =>
          ReaderTranslationController(
              workId: id,
              cache: cache,
              pageCount: 8,
              settings: () => settings,
              client: client,
              ensureSettings: () async {},
              loadImage: (i, t) async {
                loaded.add(i);
                return frame.clone();
              });
      try {
        var c = open('private-title');
        await c.translate();
        expect(c.current.bubbles.single.background, 0xff1d244c);
        await c.translate(ahead: 8);
        expect(loaded, [0, 1, 2, 3]);
        expect(client.hints.first, isEmpty);
        final last = jsonDecode(client.hints.last);
        expect(last['names'], {'桜木': '樱木'});
        expect(last['pairs'], [
          ['桜木と花子 2', '樱木和花子 2'],
          ['桜木と花子 3', '樱木和花子 3']
        ]);
        await c.translate(ahead: 3);
        expect(client.count, 4);
        const edited = ui.Rect.fromLTWH(.4, .2, .3, .5);
        c.changeBounds(0, 0, edited);
        c.dispose();
        c = open('private-title',
            settings: TranslationSettings.fromJson(options.toJson()));
        await c.translate();
        expect(c.current.bubbles.single.bounds, rectMoreOrLessEquals(edited));
        expect(client.count, 4);
        for (final f in root.listSync(recursive: true).whereType<File>()) {
          final content = f.path + await f.readAsString();
          for (final secret in [
            'private-title',
            'synthetic-credential',
            'base64',
            'https://'
          ]) {
            expect(content, isNot(contains(secret)));
          }
        }
        c.resetBounds();
        c.dispose();
        c = open('private-title');
        await c.restore(0);
        expect(c.current.bubbles.single.bounds.left, .1);
        c.discardCurrent();
        c.dispose();
        c = open('private-title');
        await c.restore(0);
        expect(c.current.bubbles, isEmpty);
        await c.translate();
        expect(client.hints.last, isEmpty);
        c.dispose();
        c = open('another-work');
        await c.restore(0);
        expect(c.current.translated, isFalse);
        await c.translate();
        c.changeBounds(0, 0, edited);
        await cache.clear();
        expect(c.current.bubbles, isEmpty);
        c.dispose();
        expect(root.listSync(recursive: true).whereType<File>(), isEmpty);
      } finally {
        frame.dispose();
        client.dispose();
        await root.delete(recursive: true);
      }
    });
  });
}
