// SPDX-License-Identifier: GPL-3.0-only
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/translation/reader_translation_controller.dart';
import 'package:jhentai/src/translation/reader_translation_cache.dart';
import 'package:jhentai/src/translation/reader_translation_toolbar.dart';
import 'package:jhentai/src/translation/translation_client.dart';
import 'package:jhentai/src/translation/translation_models.dart';
import 'package:jhentai/src/translation/translation_settings.dart';

const _ocr = (backend: 'localOcr', model: 'text-only');
const _vision = (backend: 'vision', model: 'chosen/handwriting');
const _box = Rect.fromLTWH(.2, .2, .4, .2);

class _Transport implements HttpClientAdapter {
  final calls = <Map>[];
  int lists = 0;
  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    ResponseBody response(Map data) =>
        ResponseBody.fromString(jsonEncode(data), 200, headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType]
        });
    if (options.uri.path.endsWith('/models')) {
      lists++;
      return response({
        'data': [
          {'id': _vision.model}
        ]
      });
    }
    final body = options.data as Map;
    calls.add(body);
    final item = {
      'original': 'Words',
      'translated': '译文',
      'bbox': [200, 200, 400, 600]
    };
    final content = body['model'] == _ocr.model
        ? {
            'translations': [
              {'id': 0, 'translated': '本地译文'}
            ]
          }
        : body['messages'][1]['content'][0]['text'].toString().contains('crop')
            ? item
            : {
                'bubbles': [item]
              };
    return response({
      'choices': [
        {
          'finish_reason': 'stop',
          'message': {'content': jsonEncode(content)}
        }
      ]
    });
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets(
        'switch on $platform, choose model without uploading, retain page edits',
        (tester) async {
      await tester.binding.setSurfaceSize(platform == TargetPlatform.android
          ? const Size(320, 580)
          : const Size(820, 520));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final transport = _Transport();
      final api = TranslationClient(dio: Dio()..httpClientAdapter = transport);
      const config = TranslationSettings(
          imageBackend: 'localOcr',
          textModel: 'text-only',
          visionModel: 'saved/model',
          apiKey: 'fixture',
          toolScale: 1.5);
      final c = ReaderTranslationController(
          pageCount: 3,
          client: api,
          settings: () => config,
          ensureSettings: () async {},
          loadImage: (_, __) async =>
              throw StateError('Switch should not fetch pixels'));
      c.current
        ..translated = true
        ..bubbles = [const TranslationBubble('A', '原译文', _box)]
        ..original = [const TranslationBubble('A', '原译文', _box)];
      const edited = Rect.fromLTWH(.2, .33, .4, .2);
      c.changeBounds(0, 0, edited);
      await tester.pumpWidget(MaterialApp(
          theme: ThemeData(platform: platform),
          home: Scaffold(
              body:
                  Stack(children: [ReaderTranslationToolbar(controller: c)]))));
      Future<void> tap(String name) async {
        final target = find.byKey(Key(name));
        await tester.ensureVisible(target);
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap('image-translation-tools');
      await tap('switch-image-mode');
      await tap('mode-vision');
      final model = find.byKey(const Key('reader-vision-model'));
      expect(tester.widget<TextField>(model).controller!.text, 'saved/model');
      expect(transport.lists, 0);
      await tester.enterText(model, '  ');
      await tester.pump();
      expect(
          tester
              .widget<FilledButton>(find.byKey(const Key('mode-page')))
              .onPressed,
          isNull);
      await tap('reader-pick-model');
      await tap('model-option-chosen/handwriting');
      await tap('mode-page');
      expect(c.modeFor(0), _vision);
      expect(c.modeFor(1), _ocr);
      expect(c.visionPages(0, 3), 1);
      expect(c.visionPages(1, 2), 0);
      expect(c.current.translated, isFalse);
      expect(transport.calls, isEmpty);
      expect(transport.lists, 1);
      expect(config.imageBackend, 'localOcr');
      await tap('switch-image-mode');
      await tap('mode-ocr');
      await tap('mode-page');
      expect(c.current.bubbles.single.bounds, edited);
      await tap('switch-image-mode');
      await tap('mode-vision');
      expect(tester.widget<TextField>(model).controller!.text, _vision.model);
      await tester.enterText(model, ' my/vision ');
      await tester.pump();
      await tap('mode-reading');
      expect(c.modeFor(2).model, 'my/vision');
      expect(c.visionPages(0, 3), 3);
      expect(transport.calls, isEmpty);
      c.busy = true;
      c.changed();
      await tester.pump();
      expect(
          tester
              .widget<TextButton>(find.byKey(const Key('switch-image-mode')))
              .onPressed,
          isNull);
      c.switchImageMode(_ocr, wholeReading: true);
      expect(c.modeFor(0).model, 'my/vision');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
      api.dispose();
    });
  }

  testWidgets(
      'real request payloads respect page choices, model, crops, mixed batches and isolated caches',
      (tester) async {
    await tester.runAsync(() async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('bilingual_lite/local_ocr');
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'status') {
          return {'ready': true};
        }
        if (call.method == 'recognize') {
          return [
            {
              'text': 'HELLO',
              'confidence': .95,
              'bbox': [.2, .2, .4, .6]
            }
          ];
        }
        return null;
      });
      final root = await Directory.systemTemp.createTemp('babel-modes-');
      final cache = ReaderTranslationCache(root: root);
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawColor(Colors.white, BlendMode.src);
      final picture = recorder.endRecording();
      final image = await picture.toImage(120, 120);
      picture.dispose();
      final transport = _Transport();
      final api = TranslationClient(dio: Dio()..httpClientAdapter = transport);
      ReaderTranslationController open() => ReaderTranslationController(
          workId: 'sample',
          pageCount: 3,
          client: api,
          cache: cache,
          settings: () => const TranslationSettings(
              imageBackend: 'localOcr',
              textModel: 'text-only',
              visionModel: '',
              apiKey: 'fixture',
              savePages: true,
              useContext: true),
          ensureSettings: () async {},
          loadImage: (_, __) async => image.clone());
      var c = open();
      try {
        c.switchImageMode(_vision, wholeReading: false);
        await c.translate();
        expect(c.current.translated, isTrue, reason: c.status);
        expect(transport.calls.single['model'], _vision.model);
        expect(jsonEncode(transport.calls.single), contains('image_url'));
        await c.translate(crop: _box);
        expect(c.current.bubbles.last.bounds, _box);
        c.switchImageMode(_ocr, wholeReading: false);
        await c.translate();
        expect(c.current.translated, isTrue, reason: c.status);
        expect(transport.calls.last['model'], _ocr.model);
        expect(jsonEncode(transport.calls.last), isNot(contains('image_url')));
        c.switchImageMode(_vision, wholeReading: false);
        await c.translate();
        expect(c.current.bubbles, hasLength(2));
        expect(transport.calls, hasLength(3));
        c.switchImageMode((backend: 'vision', model: 'other/vision'),
            wholeReading: false);
        await c.translate();
        expect(transport.calls.last['model'], 'other/vision');
        c.dispose();
        c = open();
        await c.translate();
        expect(c.current.bubbles.single.translated, '本地译文');
        expect(transport.calls, hasLength(4));
        c.switchImageMode(_vision, wholeReading: false);
        await c.translate();
        expect(c.current.bubbles, hasLength(2));
        c.activate(2);
        c.switchImageMode(_vision, wholeReading: false);
        await c.translate(all: true);
        expect(c.completed, 3, reason: c.status);
        expect(transport.calls.skip(4).map((e) => e['model']),
            ['text-only', _vision.model]);
        expect(jsonEncode(transport.calls[4]), isNot(contains('image_url')));
        await cache.clear();
        c.switchImageMode(_ocr, wholeReading: true);
        expect(c.page(0).bubbles, isEmpty);
        expect(c.modeFor(2), _ocr);
      } finally {
        c.dispose();
        api.dispose();
        image.dispose();
        messenger.setMockMethodCallHandler(channel, null);
        debugDefaultTargetPlatformOverride = null;
        await root.delete(recursive: true);
      }
    });
  });
}
