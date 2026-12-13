// SPDX-License-Identifier: GPL-3.0-only
import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/translation/model_picker.dart';
import 'package:jhentai/src/translation/translation_models.dart';

void main() {
  testWidgets(
      'cached models support search, refresh, selection and unknown manual IDs',
      (tester) async {
    var calls = 0;
    String? result;
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    onPressed: () async {
                      result = await showDialog<String>(
                          context: context,
                          builder: (_) => ModelPicker(
                              label: '文本模型',
                              selected: 'manual',
                              cached: const ['other', 'provider/Text'],
                              fetch: (_) async {
                                calls++;
                                return ['new/Text'];
                              }));
                    },
                    child: const Text('open'))))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(calls, 0);
    await tester.enterText(find.byKey(const Key('model-search')), 'TEXT');
    await tester.pump();
    expect(find.text('other'), findsNothing);
    expect(find.text('provider/Text'), findsOneWidget);
    await tester.tap(find.byTooltip('刷新模型列表'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    await tester.tap(find.text('new/Text'));
    await tester.pumpAndSettle();
    expect(result, 'new/Text');
  });
  testWidgets('error, empty results and retry preserve a manual fallback',
      (tester) async {
    int calls = 0;
    await tester.pumpWidget(MaterialApp(
        home: ModelPicker(
            label: '图片模型',
            selected: '',
            fetch: (_) async {
              if (++calls == 1) {
                throw const TranslationFailure('服务不可用');
              }
              return calls == 2 ? [] : ['a'];
            })));
    await tester.pumpAndSettle();
    expect(find.text('服务不可用'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('返回手动输入'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('a'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('model-search')), 'b');
    await tester.pump();
    expect(find.text('没有匹配的模型。'), findsOneWidget);
  });
  testWidgets('dismiss cancels in-flight fetch, ignoring late responses',
      (tester) async {
    final pending = Completer<List<String>>();
    late CancelToken request;
    await tester.pumpWidget(MaterialApp(
        home: ModelPicker(
            label: '文本模型',
            selected: '',
            fetch: (token) {
              request = token;
              return pending.future;
            })));
    await tester.pumpWidget(const SizedBox());
    expect(request.isCancelled, isTrue);
    pending.complete(['late']);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
