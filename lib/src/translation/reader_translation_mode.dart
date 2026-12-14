// SPDX-License-Identifier: GPL-3.0-only
import 'package:flutter/material.dart';

import 'local_ocr.dart';
import 'model_picker.dart';
import 'reader_translation_controller.dart';

/// A shortcut for this reader. It never writes the user's global defaults.
class ReaderTranslationMode extends StatelessWidget {
  final ReaderTranslationController controller;
  const ReaderTranslationMode({super.key, required this.controller});

  Future<void> _choose(BuildContext context) async {
    final c = controller;
    final page = c.activeIndex;
    await c.ensureSettings();
    if (!context.mounted || c.busy || c.activeIndex != page) {
      return;
    }
    final result = await showDialog<({ReaderImageMode mode, bool reading})>(
      context: context,
      builder: (_) => _ModeDialog(controller: c),
    );
    if (context.mounted && result != null && c.activeIndex == page) {
      c.switchImageMode(result.mode, wholeReading: result.reading);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final selected = c.modeFor(c.activeIndex);
    final vision = selected.backend == 'vision';
    final title = vision ? '视觉模型' : '本地 OCR';
    final scope = c.hasPageMode
        ? '此图'
        : c.hasReadingMode
            ? '本次阅读'
            : '';
    final model = selected.model.isEmpty ? '未选择模型' : selected.model;
    final scale = c.settings().toolScale;
    return Tooltip(
      message: '切换翻译方案 · $model',
      child: TextButton(
        key: const Key('switch-image-mode'),
        onPressed: c.busy ? null : () => _choose(context),
        style: TextButton.styleFrom(
          foregroundColor: Colors.white,
          disabledForegroundColor: Colors.white60,
          backgroundColor: Colors.white10,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          minimumSize: const Size(0, 44),
          textStyle: TextStyle(
              fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
              fontSize: 13 * scale),
        ),
        child: Row(children: [
          Icon(
              vision
                  ? Icons.cloud_upload_outlined
                  : Icons.document_scanner_outlined,
              size: 19 * scale),
          const SizedBox(width: 8),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                Text(
                    [title, if (scope.isNotEmpty) scope, if (vision) '发送图片']
                        .join(' · '),
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                Text(model,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style:
                        TextStyle(fontSize: 11 * scale, color: Colors.white70)),
              ])),
          const SizedBox(width: 4),
          const Icon(Icons.swap_horiz, size: 20),
        ]),
      ),
    );
  }
}

class _ModeDialog extends StatefulWidget {
  final ReaderTranslationController controller;
  const _ModeDialog({required this.controller});
  @override
  State<_ModeDialog> createState() => _ModeDialogState();
}

class _ModeDialogState extends State<_ModeDialog> {
  late final TextEditingController _vision;
  late bool _useVision;
  List<String>? _models;
  ReaderTranslationController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    final mode = c.modeFor(c.activeIndex);
    _useVision = mode.backend == 'vision';
    _vision = TextEditingController(
        text: _useVision ? mode.model : c.suggestedVisionModel);
  }

  @override
  void dispose() {
    _vision.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    FocusScope.of(context).unfocus();
    final selected = await showDialog<String>(
        context: context,
        builder: (_) => ModelPicker(
            label: '图片模型',
            selected: _vision.text.trim(),
            cached: _models,
            fetch: (token) async {
              final items =
                  await c.client.models(c.settings(), cancelToken: token);
              if (mounted && !token.isCancelled && items.isNotEmpty) {
                _models = items;
              }
              return items;
            }));
    if (mounted && selected != null) {
      setState(() => _vision.text = selected);
    }
  }

  void _apply(bool reading) {
    final ReaderImageMode mode = _useVision
        ? (backend: 'vision', model: _vision.text.trim())
        : (backend: 'localOcr', model: c.settings().textModel);
    Navigator.pop(context, (mode: mode, reading: reading));
  }

  @override
  Widget build(BuildContext context) {
    final model = _vision.text.trim();
    final valid = _useVision
        ? model.isNotEmpty && model.length <= 200
        : localOcr.supported;
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      title: const Text('切换翻译方案'),
      content: SizedBox(
          width: 400,
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Wrap(spacing: 8, children: [
                  ChoiceChip(
                      key: const Key('mode-ocr'),
                      label: const Text('本地 OCR'),
                      selected: !_useVision,
                      onSelected: localOcr.supported
                          ? (_) => setState(() => _useVision = false)
                          : null),
                  ChoiceChip(
                      key: const Key('mode-vision'),
                      label: const Text('视觉模型'),
                      selected: _useVision,
                      onSelected: (_) => setState(() => _useVision = true)),
                ]),
                const SizedBox(height: 12),
                if (_useVision) ...[
                  TextField(
                      controller: _vision,
                      key: const Key('reader-vision-model'),
                      autocorrect: false,
                      enableSuggestions: false,
                      maxLength: 200,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                          labelText: '图片模型',
                          hintText: '输入模型 ID 或从列表选择',
                          counterText: '',
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                              key: const Key('reader-pick-model'),
                              tooltip: '从列表选择图片模型',
                              onPressed: _pick,
                              icon: const Icon(Icons.list_alt)))),
                  const SizedBox(height: 8),
                  const Text('翻译时会向所选模型发送压缩图片或选区，可能产生费用。'),
                ] else ...[
                  Text('文本模型 · ${c.settings().textModel}'),
                  const SizedBox(height: 8),
                  const Text('在设备上识字，翻译时只发送文字和翻译配置。'),
                ],
                const SizedBox(height: 12),
                const Text('切换后点「整图」或「框选」开始翻译。「本次阅读」会应用到全书，退出阅读后恢复默认。'),
              ])),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('取消')),
        TextButton(
            key: const Key('mode-reading'),
            onPressed: valid ? () => _apply(true) : null,
            child: const Text('本次阅读')),
        FilledButton(
            key: const Key('mode-page'),
            onPressed: valid ? () => _apply(false) : null,
            child: const Text('仅当前图')),
      ],
    );
  }
}
