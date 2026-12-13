// SPDX-License-Identifier: GPL-3.0-only
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'translation_models.dart';

class ModelPicker extends StatefulWidget {
  final String label;
  final String selected;
  final List<String>? cached;
  final Future<List<String>> Function(CancelToken) fetch;
  const ModelPicker(
      {super.key,
      required this.label,
      required this.selected,
      required this.fetch,
      this.cached});

  @override
  State<ModelPicker> createState() => _ModelPickerState();
}

class _ModelPickerState extends State<ModelPicker> {
  List<String>? _items;
  String _query = '';
  String? _error;
  CancelToken? _pending;

  @override
  void initState() {
    super.initState();
    _items = widget.cached;
    if (_items == null) {
      _load();
    }
  }

  Future<void> _load() async {
    if (_pending != null) {
      return;
    }
    final token = CancelToken();
    setState(() {
      _pending = token;
      _error = null;
    });
    try {
      final items = await widget.fetch(token);
      if (mounted && !token.isCancelled) {
        _items = items;
      }
    } catch (error) {
      if (mounted && !token.isCancelled) {
        _error = error is TranslationFailure
            ? error.message
            : error is FormatException
                ? error.message
                : '无法获取模型列表。';
      }
    } finally {
      if (mounted) {
        setState(() => _pending = null);
      }
    }
  }

  @override
  void dispose() {
    _pending?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final items = _items ?? const <String>[];
    final shown = _query.isEmpty
        ? items
        : items.where((v) => v.toLowerCase().contains(_query)).toList();
    final message = _error ?? (items.isEmpty ? '服务没有返回可选的模型。' : '没有匹配的模型。');
    return Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 530, maxHeight: 540),
            child: LayoutBuilder(builder: (context, box) {
              final compact = box.maxHeight < 240;
              return Column(children: [
                if (!compact)
                  Padding(
                      padding: const EdgeInsets.fromLTRB(20, 8, 6, 0),
                      child: Row(children: [
                        Expanded(
                            child: Text('选择' + widget.label,
                                style: Theme.of(context).textTheme.titleLarge)),
                        IconButton(
                            tooltip: '刷新模型列表',
                            onPressed: _pending == null ? _load : null,
                            icon: const Icon(Icons.refresh)),
                        IconButton(
                            tooltip: '关闭',
                            onPressed: () => Navigator.pop(context),
                            icon: const Icon(Icons.close)),
                      ])),
                Padding(
                    padding: EdgeInsets.fromLTRB(
                        14, compact ? 2 : 8, 14, compact ? 2 : 12),
                    child: TextField(
                        key: const Key('model-search'),
                        autocorrect: false,
                        enableSuggestions: false,
                        onChanged: (s) =>
                            setState(() => _query = s.trim().toLowerCase()),
                        decoration: InputDecoration(
                            isDense: true,
                            border: const OutlineInputBorder(),
                            prefixIcon: const Icon(Icons.search),
                            suffixIcon: compact
                                ? IconButton(
                                    tooltip: '关闭',
                                    onPressed: () => Navigator.pop(context),
                                    icon: const Icon(Icons.close))
                                : null,
                            hintText: '搜索模型 ID'))),
                if (_pending != null) const LinearProgressIndicator(),
                if (!compact && widget.label == '图片模型')
                  const Padding(
                      padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Text('列表来自当前服务，请选择支持图片输入的模型。')),
                Expanded(
                    child: _pending != null && items.isEmpty
                        ? const Center(child: Text('正在获取模型列表…'))
                        : shown.isEmpty || _error != null
                            ? Center(
                                child: SingleChildScrollView(
                                    padding: const EdgeInsets.all(16),
                                    child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(message,
                                              textAlign: TextAlign.center),
                                          Wrap(
                                              alignment: WrapAlignment.center,
                                              children: [
                                                if (_error != null ||
                                                    items.isEmpty)
                                                  TextButton(
                                                      onPressed:
                                                          _pending == null
                                                              ? _load
                                                              : null,
                                                      child: const Text('重试')),
                                                TextButton(
                                                    onPressed: () =>
                                                        Navigator.pop(context),
                                                    child:
                                                        const Text('返回手动输入')),
                                              ])
                                        ])))
                            : ListView.builder(
                                key: ValueKey(_query),
                                itemCount: shown.length,
                                itemBuilder: (ctx, i) {
                                  final id = shown[i];
                                  final active = id == widget.selected;
                                  return ListTile(
                                      key: ValueKey('model-option-$id'),
                                      selected: active,
                                      title: Text(id),
                                      trailing: active
                                          ? const Icon(Icons.check)
                                          : null,
                                      onTap: () => Navigator.pop(context, id));
                                }))
              ]);
            })));
  }
}
