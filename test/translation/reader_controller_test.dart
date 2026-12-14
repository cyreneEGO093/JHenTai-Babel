// SPDX-License-Identifier: GPL-3.0-only
import 'dart:async';
import 'dart:ui' as ui;
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/translation/reader_translation_controller.dart';
import 'package:jhentai/src/translation/translation_client.dart';
import 'package:jhentai/src/translation/translation_settings.dart';
import 'package:jhentai/src/translation/translation_models.dart';

class FakeVision extends TranslationClient {
  int calls = 0;
  int? failAt;
  int? status;
  VoidCallback? onCall;
  @override
  Future<List<TranslationBubble>> image(
      String dataUrl, TranslationSettings settings,
      {Rect? crop, CancelToken? cancelToken}) async {
    expect(dataUrl, startsWith('data:image/jpeg;base64,'));
    calls++;
    onCall?.call();
    if (calls == failAt) {
      throw TranslationFailure('Synthetic failure', status: status);
    }
    return [
      TranslationBubble(
          'Hello', '你好', crop ?? const Rect.fromLTWH(.1, .1, .3, .2))
    ];
  }
}

void main() {
  for (final mode in [
    'manual',
    'automatic',
    'persistent',
    'cancel',
    'refusal',
    'ahead'
  ]) {
    testWidgets('whole book retry order, unique counts and limits: $mode',
        (tester) async {
      await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        Canvas(recorder);
        final picture = recorder.endRecording();
        final image = await picture.toImage(30, 40);
        picture.dispose();
        final api = FakeVision();
        final seen = <int>[];
        late ReaderTranslationController c;
        c = ReaderTranslationController(
            pageCount: 6,
            loadImage: (i, _) async {
              seen.add(i);
              if (i == 1 &&
                  mode != 'ahead' &&
                  (seen.where((p) => p == 1).length == 1 ||
                      (mode == 'persistent' && seen.length <= 3))) {
                if (mode == 'refusal') {
                  throw const TranslationFailure('模型未接受本次内容。');
                }
                throw const TranslationFailure('timeout', status: 503);
              }
              if (i == 2 && ['manual', 'cancel'].contains(mode)) {
                expect(c.canRetry, true);
                expect(c.failureSummary, contains('第 2 张'));
                await c.retryFailed();
                expect(c.canRetry, false);
                await c.retryFailed();
                if (mode == 'cancel') {
                  c.cancel();
                }
              }
              return image.clone();
            },
            client: api,
            settings: () => TranslationSettings(
                apiKey: 'offline-placeholder',
                imageBackend: 'vision',
                autoRetry: !['manual', 'cancel'].contains(mode),
                pretranslatePages: 4),
            ensureSettings: () async {});
        try {
          if (mode == 'ahead') {
            await c.translate(ahead: 50);
            expect(seen, [1, 2, 3, 4]);
            return;
          }
          await c.translate(all: true);
          if (mode == 'cancel') {
            expect(seen, [0, 1, 2]);
            expect(c.failureCount, 1);
            expect(c.completed, 1);
            return;
          }
          if (mode == 'refusal') {
            expect(seen, [0, 1, 2, 3, 4, 5]);
            expect(c.failed, 1);
            return;
          }
          expect(seen,
              mode == 'manual' ? [0, 1, 2, 1, 3, 4, 5] : [0, 1, 1, 2, 3, 4, 5]);
          if (mode == 'persistent') {
            expect(c.failed, 1);
            expect(c.completed, 5);
            expect(c.failureCount, 1);
            await c.retryFailed();
            expect(seen, [0, 1, 1, 2, 3, 4, 5, 1]);
            expect(c.completed, 1);
          } else {
            expect(c.completed, 6);
          }
          expect(c.failed, 0);
          expect(c.failureCount, 0);
          expect(c.lastRecovery, contains('第 2 张'));
          expect(c.page(1).translated, true);
        } finally {
          c.dispose();
          api.dispose();
          image.dispose();
        }
      });
    });
  }

  testWidgets(
      'discard removes crops and edited bounds, ignores active result, skips queued page and preserves other pages',
      (tester) async {
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder);
      final picture = recorder.endRecording();
      final image = await picture.toImage(30, 40);
      picture.dispose();
      final api = FakeVision();
      final c = ReaderTranslationController(
          pageCount: 4,
          loadImage: (_, __) async => image.clone(),
          client: api,
          settings: () => const TranslationSettings(
              apiKey: 'offline-placeholder', imageBackend: 'vision'),
          ensureSettings: () async {});
      await c.translate();
      await c.translate(crop: const Rect.fromLTWH(.2, .2, .1, .1));
      c.changeBounds(0, 0, const Rect.fromLTWH(.5, .5, .2, .2));
      c.selectedBubble = 0;
      c.editing = true;
      c.discardCurrent();
      c.resetBounds();
      expect(c.current.bubbles, isEmpty);
      expect(c.current.original, isEmpty);
      expect(c.current.translated, isFalse);
      expect(c.selectedBubble, isNull);
      expect(c.editing, isFalse);
      final before = api.calls;
      api.onCall = () {
        if (api.calls == before + 2) {
          c.activate(1);
          c.discardCurrent();
          c.activate(2);
          c.discardCurrent();
        }
      };
      await c.translate(all: true);
      expect(api.calls, before + 3);
      expect(c.page(0).translated, isTrue);
      expect(c.page(1).bubbles, isEmpty);
      expect(c.page(2).bubbles, isEmpty);
      expect(c.page(3).translated, isTrue);
      expect(c.completed, 2);
      expect(c.failed, 0);
      expect(c.skipped, 2);
      api.onCall = null;
      await c.translate(all: true);
      expect(api.calls, before + 5);
      expect(c.completed, 4);
      c.dispose();
      api.dispose();
      image.dispose();
    });
  });

  test('discard during initialization skips only invalidated page', () async {
    final gate = Completer<void>();
    final c = ReaderTranslationController(
        pageCount: 1,
        loadImage: (_, __) async => throw StateError('Must not load'),
        settings: () => const TranslationSettings(
            apiKey: 'offline-placeholder', imageBackend: 'vision'),
        ensureSettings: () => gate.future);
    final run = c.translate(all: true);
    c.discardCurrent();
    gate.complete();
    await run;
    expect(c.skipped, 1);
    expect(c.current.translated, isFalse);
    c.dispose();
  });
  testWidgets(
      'whole work loads unmounted pages, isolates failure, retries only missing',
      (tester) async {
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawColor(Colors.white, BlendMode.src);
      final picture = recorder.endRecording();
      final image = await picture.toImage(30, 40);
      picture.dispose();
      final loaded = <int>[];
      final client = FakeVision()..failAt = 2;
      final c = ReaderTranslationController(
          pageCount: 3,
          loadImage: (i, token) async {
            loaded.add(i);
            return image.clone();
          },
          client: client,
          settings: () => const TranslationSettings(
              apiKey: 'offline-placeholder', imageBackend: 'vision'),
          ensureSettings: () async {});
      await c.translate(all: true);
      expect(loaded, [0, 1, 2]);
      expect(c.completed, 2);
      expect(c.failed, 1);
      expect(c.page(2).translated, isTrue);
      await c.translate(all: true);
      expect(loaded, [0, 1, 2, 1]);
      expect(c.completed, 3);
      expect(c.failed, 0);
      expect(client.calls, 4);
      c.dispose();
      image.dispose();
    });
  });

  testWidgets(
      'cancel preserves completed pages; authentication failure stops batch',
      (tester) async {
    await tester.runAsync(() async {
      final picture = ui.PictureRecorder();
      Canvas(picture);
      final drawing = picture.endRecording();
      final image = await drawing.toImage(30, 40);
      drawing.dispose();
      final client = FakeVision();
      final c = ReaderTranslationController(
          pageCount: 4,
          loadImage: (_, __) async => image.clone(),
          client: client,
          settings: () => const TranslationSettings(
              apiKey: 'offline-placeholder', imageBackend: 'vision'),
          ensureSettings: () async {});
      client.onCall = () {
        if (client.calls == 2) {
          c.cancel();
        }
      };
      await c.translate(all: true);
      expect(client.calls, 2);
      expect(c.page(0).translated, isTrue);
      expect(c.page(1).translated, isFalse);
      expect(c.busy, isFalse);
      client.onCall = null;
      client.failAt = 3;
      client.status = 401;
      await c.translate(all: true);
      expect(client.calls, 3);
      expect(c.status, 'Synthetic failure');
      c.dispose();
      image.dispose();
    });
  });

  test('cancel during settings initialization cannot send requests', () async {
    final gate = Completer<void>();
    final client = FakeVision();
    final c = ReaderTranslationController(
        pageCount: 1,
        loadImage: (_, __) async => throw StateError('Must not load'),
        client: client,
        settings: () => const TranslationSettings(
            apiKey: 'offline-placeholder', imageBackend: 'vision'),
        ensureSettings: () => gate.future);
    final run = c.translate(all: true);
    c.cancel();
    gate.complete();
    await run;
    expect(client.calls, 0);
    expect(c.busy, isFalse);
    c.dispose();
  });

  test('editing clamps at image edges without shifting the resize origin', () {
    const edge = Rect.fromLTRB(.999, .999, 1, 1);
    expect(
        editTranslationBounds(edge, const Offset(.1, .1), resize: true), edge);
    const r = Rect.fromLTWH(.7, .6, .2, .3);
    expect(editTranslationBounds(r, const Offset(1, 1), resize: true),
        const Rect.fromLTRB(.7, .6, 1, 1));
    expect(editTranslationBounds(r, const Offset(-1, -1), resize: false),
        rectMoreOrLessEquals(const Rect.fromLTWH(0, 0, .2, .3)));
  });
}
