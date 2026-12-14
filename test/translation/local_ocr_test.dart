// SPDX-License-Identifier: GPL-3.0-only
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/translation/local_ocr.dart';
import 'package:jhentai/src/translation/reader_translation_cache.dart';
import 'package:jhentai/src/translation/reader_translation_controller.dart';
import 'package:jhentai/src/translation/translation_client.dart';
import 'package:jhentai/src/translation/translation_models.dart';
import 'package:jhentai/src/translation/translation_settings.dart';

class OcrTransport implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions) handler;
  OcrTransport(this.handler);
  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? stream,
          Future<void>? cancel) =>
      handler(options);
  @override
  void close({bool force = false}) {}
}

ResponseBody reply(List<Map<String, dynamic>> translations) =>
    ResponseBody.fromString(
        jsonEncode({
          'choices': [
            {
              'finish_reason': 'stop',
              'message': {
                'content': jsonEncode({'translations': translations})
              }
            }
          ]
        }),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType]
        });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final platform in [
    TargetPlatform.android,
    TargetPlatform.windows,
    TargetPlatform.linux
  ]) {
    test('new and legacy settings use the default for $platform', () {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final expected = platform == TargetPlatform.linux ? 'vision' : 'localOcr';
      expect(const TranslationSettings().imageBackend, expected);
      for (final data in <Map<String, dynamic>>[
        {},
        {'imageBackend': null},
        {'imageBackend': 'unknown'},
        {'imageBackend': 42},
        {'textModel': 'configured'},
      ]) {
        final value = TranslationSettings.fromJson(data);
        expect(value.imageBackend, expected);
        expect(value.toJson()['imageBackend'], expected);
        expect(value.forDialogue('{}').imageBackend, expected);
      }
    });

    test('saved choices survive upgrades and context changes on $platform', () {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      for (final mode in ['vision', 'localOcr']) {
        final restored = TranslationSettings.fromJson({
          'imageBackend': mode,
          'textModel': 'retained',
          'targetLang': 'Japanese',
        });
        expect(restored.imageBackend, mode);
        expect(restored.textModel, 'retained');
        expect(restored.targetLang, 'Japanese');
        expect(
            TranslationSettings.fromJson(restored.toJson())
                .forDialogue('{}')
                .imageBackend,
            mode);
      }
    });
  }

  test(
      'default Android mode stops before loading or uploading an image when models are missing',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() {
      messenger.setMockMethodCallHandler(localOcr.channel, null);
      debugDefaultTargetPlatformOverride = null;
    });
    messenger.setMockMethodCallHandler(localOcr.channel, (call) async {
      expect(call.method, 'status');
      return {'ready': false};
    });
    var loads = 0;
    final controller = ReaderTranslationController(
        pageCount: 2,
        loadImage: (_, __) async {
          loads++;
          throw StateError('Should stop before loading images');
        },
        settings: () => const TranslationSettings(apiKey: 'fixture'),
        ensureSettings: () async {});
    addTearDown(controller.dispose);
    await controller.translate();
    expect(controller.status, contains('下载本地 OCR 模型'));
    await controller.translate(crop: const ui.Rect.fromLTWH(.1, .1, .3, .3));
    expect(controller.status, contains('下载本地 OCR 模型'));
    await controller.translate(all: true);
    expect(controller.status, contains('下载本地 OCR 模型'));
    expect(loads, 0);
  });

  test('tiles preserve original resolution, cover edges and overlap', () {
    final tiles = localOcrTiles(1800, 5000);
    expect(tiles.length, 8);
    expect(tiles.first.topLeft, ui.Offset.zero);
    expect(tiles.last.bottomRight, const ui.Offset(1, 1));
    for (final t in tiles) {
      expect(t.width * 1800, lessThanOrEqualTo(1536.000001));
      expect(t.height * 5000, lessThanOrEqualTo(1536.000001));
    }
    expect(tiles[0].intersect(tiles[1]).width, greaterThan(0));
    expect(
        () => localOcrTiles(1000, 100000), throwsA(isA<TranslationFailure>()));
  });
  test('local OCR requires only a text model; vision still needs its model',
      () {
    expect(
        () =>
            const TranslationSettings(imageBackend: 'localOcr', visionModel: '')
                .validate(),
        returnsNormally);
    expect(
        () => const TranslationSettings(imageBackend: 'vision', visionModel: '')
            .validate(),
        throwsFormatException);
  });
  test('crop tiles and native normalized coordinates map to original image',
      () {
    final tiles =
        localOcrTiles(1000, 2000, crop: const ui.Rect.fromLTWH(.2, .4, .5, .3));
    final lines = parseOcrLines([
      {
        'text': 'Hello',
        'confidence': .9,
        'bbox': [.1, .1, .8, .8]
      }
    ], tiles.single);
    expect(lines.single.bounds.left, closeTo(.25, .000001));
    expect(lines.single.bounds.top, closeTo(.43, .000001));
    expect(lines.single.bounds.right, closeTo(.6, .000001));
    expect(lines.single.bounds.bottom, closeTo(.64, .000001));
  });
  test('reject malformed OCR geometry and nonfinite scores', () {
    for (final bad in [
      {
        'text': 'x',
        'confidence': .9,
        'bbox': [0, 0, 1, 2]
      },
      {
        'text': 'x',
        'confidence': double.nan,
        'bbox': [0, 0, 1, 1]
      },
      {
        'text': 'x',
        'confidence': .9,
        'bbox': [.5, 0, .2, 1]
      },
    ]) {
      expect(() => parseOcrLines([bad], const ui.Rect.fromLTWH(0, 0, 1, 1)),
          throwsA(isA<TranslationFailure>()));
    }
  });
  test('overlap duplicates removed, separated repeated dialogue retained', () {
    final lines = combineOcrLines([
      const OcrLine('HELLO', .9, ui.Rect.fromLTWH(.1, .1, .2, .05)),
      const OcrLine('HELLO', .8, ui.Rect.fromLTWH(.1, .1, .2, .05)),
      const OcrLine('HELLO', .9, ui.Rect.fromLTWH(.7, .8, .2, .05)),
    ], 1000, 1000);
    expect(lines.length, 2);
  });
  test('padded vertical columns still form one right-to-left sentence', () {
    final lines = combineOcrLines([
      const OcrLine('left', .9, ui.Rect.fromLTRB(.10, .10, .14, .23)),
      const OcrLine('right', .9, ui.Rect.fromLTRB(.13, .11, .17, .30)),
    ], 1000, 1000);
    expect(lines.single.text, 'right\nleft');
    expect(lines.single.bounds, const ui.Rect.fromLTRB(.10, .10, .17, .30));
  });
  test('do not join heavily overlapping, distant or staggered columns', () {
    const first = OcrLine('A', .9, ui.Rect.fromLTRB(.10, .10, .14, .30));
    for (final bounds in const [
      ui.Rect.fromLTRB(.11, .10, .15, .30),
      ui.Rect.fromLTRB(.24, .11, .28, .30),
      ui.Rect.fromLTRB(.13, .27, .17, .50),
    ]) {
      expect(combineOcrLines([first, OcrLine('B', .9, bounds)], 1000, 1000),
          hasLength(2));
    }
  });
  test('adjacent vertical columns read right to left', () {
    final lines = combineOcrLines([
      const OcrLine('左列', .9, ui.Rect.fromLTWH(.1, .1, .03, .3)),
      const OcrLine('右列', .9, ui.Rect.fromLTWH(.14, .1, .03, .3)),
    ], 1000, 1000);
    expect(lines.single.text, '右列\n左列');
  });
  test('different-width side notes do not fuse with vertical text', () {
    const lines = [
      OcrLine('aside', .9, ui.Rect.fromLTWH(.13, .1, .06, .2)),
      OcrLine('line', .9, ui.Rect.fromLTWH(.19, .1, .03, .2)),
    ];
    expect(combineOcrLines(lines, 1000, 1000), hasLength(2));
  });
  test('repeated effects are suppressed but short answers are retained', () {
    const b = ui.Rect.fromLTWH(.1, .1, .02, .06);
    const effect = OcrLine('カチャ', .88, b);
    const reply = OcrLine('はい', .9, b);
    expect(filterMangaEffects([effect, effect, effect, reply, reply, reply]),
        [reply, reply, reply]);
    expect(filterMangaEffects([effect, reply]), hasLength(2));
  });
  test('read a tall right panel before stacked left panels', () async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawColor(const ui.Color(0xffffffff), ui.BlendMode.src);
    final ink = ui.Paint()..color = const ui.Color(0xff111111);
    canvas.drawRect(const ui.Rect.fromLTRB(0, 0, 95, 90), ink);
    canvas.drawRect(const ui.Rect.fromLTRB(0, 100, 95, 200), ink);
    canvas.drawRect(const ui.Rect.fromLTRB(105, 0, 200, 200), ink);
    final pic = recorder.endRecording();
    final img = await pic.toImage(200, 200);
    try {
      final out = await arrangeMangaLines(const [
        OcrLine('a', .9, ui.Rect.fromLTWH(.1, .03, .03, .21)),
        OcrLine('b', .9, ui.Rect.fromLTWH(.1, .6, .03, .21)),
        OcrLine('c', .9, ui.Rect.fromLTWH(.7, .1, .03, .21)),
        OcrLine('d', .9, ui.Rect.fromLTWH(.6, .7, .03, .21)),
      ], img);
      expect(out.map((l) => l.text), ['c', 'd', 'a', 'b']);
    } finally {
      img.dispose();
      pic.dispose();
    }
  });
  test('OCR sends bounded text-only batches and restores IDs/geometry',
      () async {
    var requests = 0;
    final dio = Dio()
      ..httpClientAdapter = OcrTransport((options) async {
        requests++;
        final body = options.data as Map;
        expect(body['model'], 'text-model');
        expect(body['max_tokens'], 1500);
        expect(jsonEncode(body), isNot(contains('image_url')));
        final messages = body['messages'] as List;
        expect(messages[1]['content'], isA<String>());
        expect(messages[0]['content'], contains('固定名'));
        final items = jsonDecode(messages[1]['content']) as List;
        expect(items.length, lessThanOrEqualTo(4));
        for (final item in items) {
          expect((item as Map).keys, unorderedEquals(['id', 'text']));
        }
        return reply(items.reversed
            .map((item) => {'id': item['id'], 'translated': '测试译文'})
            .toList());
      });
    final client = TranslationClient(dio: dio);
    final lines = List.generate(5,
        (i) => OcrLine('HELLO $i', .9, ui.Rect.fromLTWH(.1, .1 * i, .2, .05)));
    final result = await client.ocrText(
        lines,
        const TranslationSettings(
            apiKey: 'placeholder',
            textModel: 'text-model',
            glossary: 'name = 固定名'));
    expect(requests, 2);
    expect(result.map((b) => b.bounds), lines.map((b) => b.bounds));
    client.dispose();
  });
  test(
      'performance and retry settings are bounded and do not invalidate saved translations',
      () {
    const initial = TranslationSettings(imageBackend: 'localOcr');
    final value = TranslationSettings.fromJson({
      ...initial.toJson(),
      'ocrThreads': 100,
      'pretranslatePages': 99,
      'autoRetry': false
    });
    expect(value.ocrThreads, 8);
    expect(value.pretranslatePages, 20);
    expect(value.forDialogue('{}').autoRetry, false);
    expect(translationIdentity(initial), translationIdentity(value));
    expect(initial.autoRetry, true);
  });

  for (final changed in [false, true]) {
    test('retry preserves only validated OCR batches, changed page: $changed',
        () async {
      final sent = <int>[];
      final client = TranslationClient(
          dio: Dio()
            ..httpClientAdapter = OcrTransport((options) async {
              final messages = (options.data as Map)['messages'] as List;
              final items = jsonDecode(messages[1]['content']) as List;
              sent.add(items.length);
              if (sent.length == 2) {
                return reply([]);
              }
              return reply([
                for (final item in items) {'id': item['id'], 'translated': '已译'}
              ]);
            }));
      addTearDown(client.dispose);
      const config =
          TranslationSettings(apiKey: 'placeholder', imageBackend: 'localOcr');
      final progress = OcrPageProgress();
      final lines = List.generate(5,
          (i) => OcrLine('LINE $i', .9, ui.Rect.fromLTWH(.1, .1 * i, .2, .05)));
      await expectLater(
          client.ocrText(lines, config, progress: progress),
          throwsA(isA<TranslationFailure>()
              .having((e) => e.retryable, 'transient', true)));
      if (changed) {
        lines[0] = OcrLine('UPDATED', .9, lines[0].bounds);
      }
      final result = await client.ocrText(lines, config, progress: progress);
      expect(sent, changed ? [4, 1, 4, 1] : [4, 1, 1]);
      expect(result.map((b) => b.original), lines.map((l) => l.text));
    });
  }

  test('optional dialogue keeps grounded names across text-only OCR batches',
      () async {
    final prompts = <String>[];
    final dio = Dio()
      ..httpClientAdapter = OcrTransport((options) async {
        final body = options.data as Map;
        final messages = body['messages'] as List;
        prompts.add(messages.first['content'] as String);
        expect(jsonEncode(body), isNot(contains('image_url')));
        final items = jsonDecode(messages.last['content']) as List;
        for (final item in items) {
          expect((item as Map).keys.toSet(), {'id', 'text'});
        }
        return reply([
          for (final item in items)
            {
              'id': item['id'],
              'translated': '你好，樱木',
              'terms': {'桜木': '樱木', '不存在': '樱木', '桜木さん': '错误'}
            }
        ]);
      });
    final client = TranslationClient(dio: dio);
    const line = OcrLine('桜木さん', .9, ui.Rect.fromLTWH(.1, .1, .2, .2));
    const config = TranslationSettings(
        apiKey: 'placeholder', imageBackend: 'localOcr', useContext: true);
    final result = await client.ocrText(
        List.filled(5, line), config.forDialogue('{"names":{"佐藤":"Sato"}}'));
    expect(prompts, hasLength(2));
    expect(prompts.first, contains('Sato'));
    expect(prompts.first, isNot(contains('precedingLines')));
    expect(prompts.last, contains('precedingLines'));
    expect(prompts.last, contains('樱木'));
    expect(prompts.last, isNot(contains('不存在')));
    expect(result.last.terms, {'桜木': '樱木'});
    await client.ocrText(
        [line],
        const TranslationSettings(
            apiKey: 'placeholder', imageBackend: 'localOcr'));
    expect(prompts.last, isNot(contains('priorDialogue')));
    expect(prompts.last, isNot(contains('樱木')));
    client.dispose();
  });
  test('cancelled OCR translation never sends request', () async {
    var sent = false;
    final client = TranslationClient(
        dio: Dio()
          ..httpClientAdapter = OcrTransport((_) async {
            sent = true;
            return reply([]);
          }));
    final token = CancelToken()..cancel();
    await expectLater(
        client.ocrText(
            [const OcrLine('HELLO', .9, ui.Rect.fromLTWH(0, 0, .2, .2))],
            const TranslationSettings(apiKey: 'placeholder'),
            cancelToken: token),
        throwsA(isA<DioException>()));
    expect(sent, false);
    client.dispose();
  });
  test('missing/duplicate model IDs fail without image fallback', () async {
    final client = TranslationClient(
        dio: Dio()
          ..httpClientAdapter = OcrTransport((_) async => reply([
                {'id': 0, 'translated': '你好'},
                {'id': 0, 'translated': '你好'}
              ])));
    await expectLater(
        client.ocrText([
          const OcrLine('HELLO', .9, ui.Rect.fromLTWH(0, 0, .2, .2)),
          const OcrLine('WORLD', .9, ui.Rect.fromLTWH(0, .4, .2, .2))
        ], const TranslationSettings(apiKey: 'placeholder')),
        throwsA(isA<TranslationFailure>()));
    client.dispose();
  });
  test('model download rejects truncated data and cleans only its partial file',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final directory = await Directory.systemTemp.createTemp('local-ocr-test-');
    final keep = File('${directory.path}/unrelated.txt')
      ..writeAsStringSync('keep');
    const channel = MethodChannel('ocr-test-channel');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel,
            (call) async => {'directory': directory.path, 'ready': false});
    final dio = Dio()
      ..httpClientAdapter = OcrTransport((request) async {
        expect(request.headers['authorization'], isNull);
        expect(request.uri.scheme, 'https');
        return ResponseBody.fromString('bad model', 200);
      });
    try {
      await expectLater(
          LocalOcrService(channel: channel)
              .install(CancelToken(), (_) {}, transport: dio),
          throwsA(isA<TranslationFailure>()));
      expect(await directory.list().length, 1);
      expect(await keep.readAsString(), 'keep');
    } finally {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
      dio.close();
      await directory.delete(recursive: true);
    }
  });
}
