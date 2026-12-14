// SPDX-License-Identifier: GPL-3.0-only
// Synthetic fixture and a loopback OpenAI-compatible API. Windows CI also
// exercises the pinned model download and local OCR on a fresh runner.
import 'local_ocr_test.dart' as native_ocr;
import 'dart:convert';
import 'package:archive/archive.dart';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_view/photo_view.dart';
import 'package:get/get.dart';
import 'package:dio/dio.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/main.dart' as app;
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/widget/eh_image.dart';
import 'package:jhentai/src/translation/translation_image_layer.dart';
import 'package:jhentai/src/translation/reader_translation_controller.dart';
import 'package:jhentai/src/translation/reader_translation_toolbar.dart';
import 'package:jhentai/src/translation/reader_image_loader.dart';
import 'package:extended_image/extended_image.dart';
import 'package:jhentai/src/translation/translation_store.dart';
import 'package:jhentai/src/translation/translation_settings_page.dart';
import 'package:jhentai/src/translation/translation_widgets.dart';
import 'package:jhentai/src/translation/selection_translation.dart';

Future<void> waitFor(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 120; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (finder.evaluate().isNotEmpty) {
      return;
    }
  }
  throw TestFailure('Timed out waiting for $finder');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows && Platform.environment['GITHUB_ACTIONS'] == 'true') {
    group('Windows OCR', native_ocr.main);
  }
  testWidgets(
      'native BYOK, cached reader image, whole/crop overlay, editing and text',
      (tester) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawColor(const Color(0xffdceee8), BlendMode.src);
    canvas.drawRect(
        const Rect.fromLTWH(150, 200, 600, 350), Paint()..color = Colors.white);
    canvas.drawRect(const Rect.fromLTWH(900, 1600, 550, 350),
        Paint()..color = Colors.white);
    final painter = TextPainter(
        text: const TextSpan(
            text: 'HELLO!\nA synthetic translation test.',
            style: TextStyle(color: Colors.black, fontSize: 45)),
        textDirection: TextDirection.ltr)
      ..layout(maxWidth: 580);
    painter.paint(canvas, const Offset(160, 240));
    final picture = recorder.endRecording();
    final fixture = await picture.toImage(1600, 2400);
    final png = (await fixture.toByteData(format: ui.ImageByteFormat.png))!
        .buffer
        .asUint8List();
    fixture.dispose();
    picture.dispose();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final requests = <Map<String, dynamic>>[];
    var imageDownloads = 0;
    var modelRequests = 0;
    server.listen((request) async {
      try {
        if (request.uri.path == '/fixture.png') {
          imageDownloads++;
          request.response.headers.contentType = ContentType('image', 'png');
          request.response.add(png);
        } else {
          request.response.headers.contentType = ContentType.json;
          expectSync(request.headers.value('authorization'),
              'Bearer integration-placeholder');
          expectSync(request.headers.value('cookie'), isNull);
          if (request.uri.path == '/v1/models') {
            modelRequests++;
            expectSync(request.method, 'GET');
            request.response.write(jsonEncode({
              'data': [
                {'id': 'mock-text'},
                {'id': 'mock-vision'}
              ]
            }));
          } else {
            final body = jsonDecode(await utf8.decoder.bind(request).join())
                as Map<String, dynamic>;
            requests.add(body);
            expectSync(body['max_tokens'], 1500);
            expectSync(body['temperature'], .1);
            final content = body['messages'][1]['content'];
            dynamic result;
            if (content is String) {
              final items = jsonDecode(content) as List;
              result = {
                'translations': [
                  for (final item in items)
                    {'id': item['id'], 'translated': '离线文本翻译测试。'}
                ]
              };
            } else if ((body['messages'][0]['content'] as String)
                .contains('cropped image')) {
              result = {'original': 'Hello', 'translated': '框选测试成功'};
            } else {
              result = {
                'bubbles': [
                  {
                    'original': 'HELLO!',
                    'translated': '整图测试成功',
                    'bbox': [100, 100, 260, 460]
                  }
                ]
              };
            }
            request.response.write(jsonEncode({
              'choices': [
                {
                  'finish_reason': 'stop',
                  'message': {'content': jsonEncode(result)}
                }
              ]
            }));
          }
        }
      } finally {
        await request.response.close();
      }
    });
    await translationStore.load();
    final oldSettings = translationStore.settings;
    try {
      await tester
          .pumpWidget(const MaterialApp(home: TranslationSettingsPage()));
      await waitFor(tester, find.byKey(const Key('translation-baseUrl')));
      // Exercise the opt-in vision path even on a fresh Android profile.
      final backend = find.byKey(const Key('translation-imageBackend'));
      if (tester
              .widget<DropdownButtonFormField<String>>(backend)
              .initialValue !=
          'vision') {
        await tester.tap(backend);
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining('视觉模型（发送图片）').last);
        await tester.pumpAndSettle();
      }
      await tester.enterText(find.byKey(const Key('translation-baseUrl')),
          'http://127.0.0.1:${server.port}/v1');
      await tester.enterText(find.byKey(const Key('translation-apiKey')),
          'integration-placeholder');
      final textField = find.byKey(const Key('translation-textModel'));
      final visionField = find.byKey(const Key('translation-visionModel'));
      await tester.enterText(textField, '');
      // Keep both fields mounted in the lazy settings list on small windows.
      await Scrollable.ensureVisible(tester.element(visionField),
          alignment: .5);
      await tester.enterText(visionField, '');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump(const Duration(milliseconds: 350));
      Future<void> pick(String key, String id) async {
        final open = find.byKey(Key('choose-$key'));
        await Scrollable.ensureVisible(
            tester.element(find.byKey(Key('translation-$key'))),
            alignment: .5);
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(open);
        final option = find.byKey(ValueKey('model-option-$id'));
        await waitFor(tester, option);
        await tester.pump(const Duration(milliseconds: 350));
        await tester.enterText(
            find.byKey(const Key('model-search')), id.toUpperCase());
        await tester.pump(const Duration(milliseconds: 300));
        await tester.ensureVisible(option);
        await tester.tap(option);
        await tester.pump(const Duration(milliseconds: 450));
      }

      await pick('textModel', 'mock-text');
      await pick('visionModel', 'mock-vision');
      expect(modelRequests, 1);
      expect(tester.widget<TextField>(textField).controller!.text, 'mock-text');
      expect(tester.widget<TextField>(visionField).controller!.text,
          'mock-vision');
      await tester.enterText(textField, 'my-manual-text');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.scrollUntilVisible(find.text('保存设置'), 500,
          scrollable: find
              .descendant(
                  of: find.byType(ListView), matching: find.byType(Scrollable))
              .first);
      await tester.tap(find.text('保存设置'));
      await waitFor(tester, find.text('已保存。只在点击翻译后发送内容。'));
      expect(translationStore.settings.imageBackend, 'vision');
      expect(translationStore.settings.textModel, 'my-manual-text');
      expect(translationStore.settings.visionModel, 'mock-vision');
      debugPrint('MODEL_PICKER_AND_MANUAL_ENTRY=passed');
      const secure = FlutterSecureStorage(
          aOptions: AndroidOptions(encryptedSharedPreferences: true));
      expect(await secure.read(key: 'bilingual-lite-api-key'),
          'integration-placeholder');
      final prefs = File(
          '${(await getApplicationSupportDirectory()).path}/bilingual-lite-settings.json');
      expect(await prefs.readAsString(),
          isNot(contains('integration-placeholder')));
      await tester.tap(find.text('查询模型验证连接'));
      await waitFor(tester, find.textContaining('连接成功'));

      final screenshotKey = GlobalKey();
      final zoom = PhotoViewController();
      final session = ReaderTranslationController(
          pageCount: 3,
          loadImage: (index, token) => loadTranslationFrame(
              ExtendedNetworkImageProvider(
                  'http://127.0.0.1:${server.port}/fixture.png?page=$index',
                  cache: true),
              token));
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: SafeArea(
                  child: RepaintBoundary(
                      key: screenshotKey,
                      child: ReaderTranslationScope(
                          controller: session,
                          child: Stack(children: [
                            Column(children: [
                              const TranslatableText(
                                  source: 'A synthetic title.',
                                  child: Text('A synthetic title.')),
                              Expanded(
                                  child: PhotoView.customChild(
                                      controller: zoom,
                                      initialScale: 1.0,
                                      minScale: 1.0,
                                      maxScale: 3.0,
                                      child: Center(
                                          child: EHImage(
                                              galleryImage: GalleryImage(
                                                  url:
                                                      'http://127.0.0.1:${server.port}/fixture.png'),
                                              translationId:
                                                  'integration-synthetic',
                                              containerWidth: 300,
                                              containerHeight: 450)))),
                            ]),
                            ReaderTranslationToolbar(controller: session),
                          ])))))));
      await waitFor(tester, find.byType(TranslationImageLayer));
      await tester.tap(find.byKey(const Key('translate-text')));
      await waitFor(tester, find.byKey(const Key('translated-text')));
      await tester.tap(find.byKey(const Key('image-translation-tools')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('translate-image')));
      await waitFor(tester, find.text('整图测试成功'));
      expect(imageDownloads,
          1); // Uses the reader's decoded frame, not a second download.
      final before =
          tester.getRect(find.byKey(const Key('translation-bubble-0')));
      final toolRect =
          tester.getRect(find.byKey(const Key('image-translation-tools')));
      zoom.scale = 1.2;
      await tester.pump(const Duration(milliseconds: 400));
      final zoomed =
          tester.getRect(find.byKey(const Key('translation-bubble-0')));
      expect(zoomed.width, closeTo(before.width * 1.2, 1));
      expect(tester.getRect(find.byKey(const Key('image-translation-tools'))),
          toolRect);
      zoom.scale = 1.0;
      await tester.pump(const Duration(milliseconds: 400));
      expect(
          find.byKey(const Key('translation-move-corner-0-0')), findsNothing);
      await tester.ensureVisible(find.text('调整'));
      await tester.tap(find.text('调整'));
      await tester.pump();
      final bubbleFinder = find.byKey(const Key('translation-bubble-0'));
      // Move the toolbar away from the first bubble before dragging it.
      await tester.drag(find.byKey(const Key('translation-toolbar-drag-bar')),
          const Offset(0, 400));
      await tester.pump();
      await tester.drag(find.byKey(const Key('translation-move-corner-0-0')),
          const Offset(15, 20));
      await tester.pump();
      expect(tester.getRect(bubbleFinder).left, greaterThan(before.left));
      await tester.drag(find.byKey(const Key('translation-resize-corner-0-0')),
          const Offset(20, 20));
      await tester.pump();
      expect(tester.getRect(bubbleFinder).width, greaterThan(before.width));
      await tester.ensureVisible(find.text('完成调整'));
      await tester.tap(find.text('完成调整'));
      await tester.pump();
      expect(
          find.byKey(const Key('translation-move-corner-0-0')), findsNothing);
      expect(
          find.byKey(const Key('translation-resize-corner-0-0')), findsNothing);
      await tester.ensureVisible(find.byKey(const Key('snip-image')));
      await tester.tap(find.byKey(const Key('snip-image')));
      await tester.pump();
      // Request a second piece directly inside the first translated region.
      final existing = tester.getRect(bubbleFinder);
      final gesture =
          await tester.startGesture(existing.topLeft + const Offset(6, 6));
      await gesture.moveBy(Offset(existing.width * .7, existing.height * .7));
      await gesture.up();
      await waitFor(tester, find.text('整图测试成功\n框选测试成功'));
      expect(session.current.bubbles, hasLength(2));
      final second = find.byKey(const Key('translation-bubble-1'));
      expect(second, findsNothing);
      final toggle = find.byKey(const Key('toggle-dialogue-groups'));
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pump();
      expect(second, findsOneWidget);
      await tester.tap(toggle);
      await tester.pump();
      expect(second, findsNothing);
      debugPrint('REVERSIBLE_DIALOGUE_GROUPS=passed');
      expect(requests.length, 3);
      await tester.ensureVisible(find.byKey(const Key('translate-all-images')));
      await tester.tap(find.byKey(const Key('translate-all-images')));
      await waitFor(tester, find.textContaining('整页翻译完成'));
      expect(session.completed, 3);
      expect(session.failed, 0);
      expect(session.page(1).translated, isTrue);
      expect(session.page(2).translated, isTrue);
      expect(requests.length, 5);
      expect(imageDownloads, 3);
      expect(find.byKey(const Key('image-translation-tools')), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 250));
      session.toggleEditing();
      await tester.pump(const Duration(milliseconds: 250));
      final boundary = screenshotKey.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
      final capture = await boundary.toImage(pixelRatio: 1);
      final bytes = await capture.toByteData(format: ui.ImageByteFormat.png);
      final output =
          '${(await getApplicationSupportDirectory()).path}/translation-smoke.png';
      await File(output).writeAsBytes(bytes!.buffer.asUint8List());
      capture.dispose();
      // Printed path contains no user content; the fixture is generated above.
      debugPrint('TRANSLATION_SMOKE_SCREENSHOT=$output');
      final beforeClear = requests.length;
      var saved = false;
      await session.exportBook(save: (file) async {
        final cbz =
            ZipDecoder().decodeBytes(await file.readAsBytes(), verify: true);
        expect(cbz.files.map((f) => f.name),
            ['000001.png', '000002.png', '000003.png']);
        saved = true;
        return true;
      });
      expect(saved, isTrue, reason: session.status);
      expect(requests.length, beforeClear);
      debugPrint('READER_CBZ_ROUNDTRIP=passed');
      await tester.pump();
      await tester
          .ensureVisible(find.byKey(const Key('discard-image-translation')));
      await tester.tap(find.byKey(const Key('discard-image-translation')));
      await tester.pump();
      expect(session.current.bubbles, isEmpty);
      expect(session.current.original, isEmpty);
      expect(find.byKey(const Key('translation-bubble-0')), findsNothing);
      expect(requests.length, beforeClear);
      expect(session.page(1).translated, isTrue);
      await tester.ensureVisible(find.byKey(const Key('translate-image')));
      await tester.tap(find.byKey(const Key('translate-image')));
      await waitFor(tester, find.text('整图测试成功'));
      expect(requests.length, beforeClear + 1);
      final action = selectionTranslationItem(
          tester.element(find.byType(Scaffold)), 'Selected synthetic text.');
      action.onPressed!();
      await waitFor(tester, find.byKey(const Key('selection-translated-text')));
      expect(requests.length, beforeClear + 2);
      expect(
          (jsonDecode(requests.last['messages'][1]['content']) as List)
              .single['text'],
          'Selected synthetic text.');
      await tester.tap(find.byKey(const Key('close-selection-translation')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpWidget(const SizedBox());
      zoom.dispose();
      session.dispose();
    } finally {
      await translationStore.save(oldSettings);
      await server.close(force: true);
    }
  });

  testWidgets('complete app starts offline and opens translation settings',
      (tester) async {
    // Block network both in this test zone and in callbacks from the app zone.
    final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    proxy.listen((request) async {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      request.response.write('Offline startup test');
      await request.response.close();
    });
    final previousOverrides = HttpOverrides.current;
    final previousFlutterError = FlutterError.onError;
    final previousPlatformError = ui.PlatformDispatcher.instance.onError;
    final freshLogs =
        await Directory.systemTemp.createTemp('bilingual-startup-');
    await log.clear();
    log.logDirPath = '${freshLogs.path}/logs';
    try {
      await HttpOverrides.runWithHttpOverrides(() async {
        await app.main([]);
        // The app installs production error/proxy handlers during init. Keep
        // the test binding's error collection and deny network in onReady too.
        FlutterError.onError = previousFlutterError;
        ui.PlatformDispatcher.instance.onError = previousPlatformError;
        HttpOverrides.global = _OfflineHttpOverrides(proxy.port);
        await waitFor(tester, find.byType(app.MyApp));
        await tester.pump(const Duration(seconds: 1));
        Get.offAllNamed(Routes.setting);
        await waitFor(tester, find.text('双语轻译 · BYOK'));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.tap(find.text('双语轻译 · BYOK'));
        await waitFor(tester, find.byKey(const Key('translation-apiKey')));
        expect(find.byType(TranslationSettingsPage), findsOneWidget);
        expect(tester.takeException(), isNull);
        debugPrint('FULL_APP_OFFLINE_STARTUP=passed');
        final drawing = ui.PictureRecorder();
        Canvas(drawing).drawColor(Colors.white, BlendMode.src);
        final picture = drawing.endRecording();
        final frame = await picture.toImage(300, 450);
        picture.dispose();
        final data = (await frame.toByteData(format: ui.ImageByteFormat.png))!
            .buffer
            .asUint8List();
        frame.dispose();
        final fixture = File('${freshLogs.path}/reader.png');
        await fixture.writeAsBytes(data);
        Get.offAllNamed(Routes.read,
            arguments: ReadPageInfo(
                mode: ReadMode.local,
                galleryTitle: 'Synthetic reader',
                initialIndex: 0,
                pageCount: 3,
                readProgressRecordStorageKey: 'bilingual-offline-reader',
                useSuperResolution: false,
                images: List.generate(
                    3,
                    (_) => GalleryImage(
                        url: '',
                        path: fixture.path,
                        downloadStatus: DownloadStatus.downloaded))));
        await waitFor(tester, find.byKey(const Key('image-translation-tools')));
        await waitFor(tester, find.byType(TranslationImageLayer));
        expect(
            find.byKey(const Key('image-translation-tools')), findsOneWidget);
        final reader = Get.find<ReadPageLogic>();
        reader.translation.activate(1);
        reader.recordReadProgress(0);
        expect(reader.translation.activeIndex, 1);
        reader.recordReadProgress(2);
        expect(reader.translation.activeIndex, 2);
        final unmounted = await reader.translation.loadImage(2, CancelToken());
        expect(unmounted.width, 300);
        unmounted.dispose();
        expect(tester.takeException(), isNull);
        debugPrint('FULL_APP_READER_SINGLE_TOOLBAR_AND_LOCAL_LOADING=passed');
        Get.offAllNamed(Routes.setting);
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pumpWidget(const SizedBox());
      }, _OfflineHttpOverrides(proxy.port));
    } finally {
      FlutterError.onError = previousFlutterError;
      ui.PlatformDispatcher.instance.onError = previousPlatformError;
      HttpOverrides.global = previousOverrides;
      await proxy.close(force: true);
    }
  });
}

class _OfflineHttpOverrides extends HttpOverrides {
  final int port;
  _OfflineHttpOverrides(this.port);
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..findProxy = (_) => 'PROXY 127.0.0.1:$port';
}
