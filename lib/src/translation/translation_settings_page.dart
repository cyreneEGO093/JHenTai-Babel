// SPDX-License-Identifier: GPL-3.0-only
import 'package:flutter/material.dart';
import 'translation_settings.dart';
import 'reader_translation_cache.dart';
import 'translation_store.dart';
import 'translation_widgets.dart';
import 'model_picker.dart';
import 'local_ocr.dart';
import 'package:dio/dio.dart';

Future<void> openTranslationSettings(BuildContext context) =>
    Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => const TranslationSettingsPage()),
    );

class TranslationSettingsPage extends StatefulWidget {
  const TranslationSettingsPage({super.key});
  @override
  State<TranslationSettingsPage> createState() =>
      _TranslationSettingsPageState();
}

class _TranslationSettingsPageState extends State<TranslationSettingsPage> {
  final _fields = <String, TextEditingController>{};
  bool _loaded = false;
  bool _useContext = false;
  bool _savePages = false;
  int _threads = 0, _ahead = 3;
  bool _autoRetry = true;

  Future<void> _clearCache() async {
    final consent = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                title: const Text('删除所有作品的本地译文？'),
                content: const Text('当前阅读中的译文和框位也会清空，正在翻译的任务会停止。原图和导出文件会保留。'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('取消')),
                  FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('全部清空'))
                ]));
    if (!mounted || consent != true) {
      return;
    }
    try {
      await readerTranslationCache.clear();
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('本地译文已清空')));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('部分缓存未能删除，请重试')));
      }
    }
  }

  bool _busy = false;
  bool _showKey = false;
  String? _message;
  double _opacity = .94;
  double _fontSize = 16;
  double _scale = 1;
  List<String>? _modelIds;
  CancelToken? _checking;
  int _connection = 0;

  void _connectionEdited(String _) {
    _connection++;
    _modelIds = null;
    _checking?.cancel();
    if (_message != null) {
      setState(() => _message = null);
    }
  }

  Future<List<String>> _fetchModels(CancelToken token) async {
    final revision = _connection;
    final ids = await translationClient.models(_value(), cancelToken: token);
    if (mounted && !token.isCancelled && _connection == revision) {
      _modelIds = ids.isEmpty ? null : ids;
    }
    return ids;
  }

  Future<void> _chooseModel(String key, String label) async {
    final revision = _connection;
    final controller = _fields[key]!;
    FocusScope.of(context).unfocus();
    final selected = await showDialog<String>(
        context: context,
        builder: (_) => ModelPicker(
            label: label,
            selected: controller.text.trim(),
            cached: _modelIds,
            fetch: _fetchModels));
    if (!mounted || revision != _connection || selected == null) {
      return;
    }
    controller.value = TextEditingValue(
        text: selected,
        selection: TextSelection.collapsed(offset: selected.length));
    setState(() => _message = null);
  }

  CancelToken? _download;
  double _downloadProgress = 0;
  bool _modelsReady = false;

  @override
  void initState() {
    super.initState();
    translationStore.load().then((_) {
      if (!mounted) {
        return;
      }
      final settings = translationStore.settings;
      for (final item in settings.toJson().entries) {
        if (item.value is String) {
          _fields[item.key] = TextEditingController(text: item.value as String);
        }
      }
      _fields['apiKey'] = TextEditingController(text: settings.apiKey);
      setState(() {
        _useContext = settings.useContext;
        _savePages = settings.savePages;
        _threads = settings.ocrThreads;
        _ahead = settings.pretranslatePages;
        _autoRetry = settings.autoRetry;
        _opacity = settings.opacity;
        _fontSize = settings.fontSize;
        _scale = settings.toolScale;
        _message = translationStore.loadError;
        _loaded = true;
      });
      _refreshModels();
    });
  }

  @override
  void dispose() {
    _download?.cancel();
    _checking?.cancel();
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _refreshModels() async {
    if (!localOcr.supported) {
      return;
    }
    try {
      final state = await localOcr.status();
      if (mounted) {
        setState(() => _modelsReady = state['ready'] == true);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _modelsReady = false);
      }
    }
  }

  Future<void> _manageModels({bool remove = false}) async {
    final token = CancelToken();
    setState(() {
      _download = token;
      _downloadProgress = 0;
      _message = null;
    });
    try {
      if (remove) {
        await localOcr.remove();
      } else {
        await localOcr.install(token, (value) {
          if (mounted) {
            setState(() => _downloadProgress = value);
          }
        });
      }
      if (mounted) {
        setState(
            () => _message = remove ? '已删除本地模型。' : '模型校验完成，可保存并使用本地 OCR 模式。');
      }
    } catch (error) {
      if (mounted) {
        setState(() => _message =
            token.isCancelled ? '模型下载已取消。' : translationError(error));
      }
    } finally {
      if (mounted) {
        setState(() => _download = null);
        await _refreshModels();
      }
    }
  }

  TranslationSettings _value() => TranslationSettings.fromJson({
        for (final entry in _fields.entries)
          if (entry.key != 'apiKey') entry.key: entry.value.text.trim(),
        'useContext': _useContext,
        'savePages': _savePages,
        'ocrThreads': _threads,
        'pretranslatePages': _ahead,
        'autoRetry': _autoRetry,
        'opacity': _opacity,
        'fontSize': _fontSize,
        'toolScale': _scale,
      }, apiKey: _fields['apiKey']!.text.trim());

  Future<void> _save({bool test = false}) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final value = _value();
      if (test) {
        final token = _checking = CancelToken();
        final models = await _fetchModels(token);
        if (mounted && !token.isCancelled) {
          final message = models.isEmpty
              ? '连接成功，未返回可选模型，可手动输入模型 ID。'
              : '连接成功，已获取 ' +
                  models.length.toString() +
                  ' 个模型。点模型输入框右侧的列表按钮选择。';
          setState(() => _message = message);
        }
      } else {
        await translationStore.save(value);
        if (mounted) {
          setState(() => _message =
              value.imageBackend == 'localOcr' && !_modelsReady
                  ? '已保存。首次使用本地 OCR 前，请在上方点「下载／校验模型」。'
                  : '已保存。只在点击翻译后发送内容。');
        }
      }
    } catch (error) {
      if (mounted && _checking?.isCancelled != true) {
        setState(() => _message = translationError(error));
      }
    } finally {
      _checking = null;
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Widget _field(String key, String label,
          {int lines = 1, int? max, String? hint}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: TextField(
          key: Key('translation-$key'),
          controller: _fields[key],
          maxLines: lines,
          maxLength: max,
          onChanged:
              key == 'baseUrl' || key == 'apiKey' ? _connectionEdited : null,
          obscureText: key == 'apiKey' && !_showKey,
          enableSuggestions: key != 'apiKey',
          autocorrect: key != 'apiKey',
          decoration: InputDecoration(
            labelText: label,
            helperText: hint,
            helperMaxLines: 4,
            border: const OutlineInputBorder(),
            suffixIcon: key == 'apiKey'
                ? IconButton(
                    tooltip: '显示／隐藏密钥',
                    icon: Icon(
                        _showKey ? Icons.visibility_off : Icons.visibility),
                    onPressed: () => setState(() => _showKey = !_showKey))
                : key == 'textModel' || key == 'visionModel'
                    ? IconButton(
                        key: Key('choose-$key'),
                        tooltip: '从列表选择$label',
                        onPressed:
                            _busy ? null : () => _chooseModel(key, label),
                        icon: const Icon(Icons.list_alt_rounded))
                    : null,
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('双语轻译 · BYOK')),
        body: !_loaded
            ? const Center(child: CircularProgressIndicator())
            : Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: ListView(
                      padding: const EdgeInsets.all(20),
                      children: [
                        const Text(
                            '点击翻译时，文字及翻译配置会发送到下面的 API 服务；视觉模式还会发送压缩图片，本地 OCR 模式只发送识别文字。API Key 由用户提供，调用可能收费。视觉模式的图片模型必须支持图片输入。'),
                        const SizedBox(height: 20),
                        DropdownButtonFormField<String>(
                          key: const Key('translation-imageBackend'),
                          isExpanded: true,
                          initialValue: _fields['imageBackend']!.text,
                          decoration:
                              const InputDecoration(labelText: '图片翻译方式'),
                          items: [
                            if (localOcr.supported)
                              const DropdownMenuItem(
                                  value: 'localOcr',
                                  child: Text('本地 OCR + 文本翻译（默认）')),
                            DropdownMenuItem(
                                value: 'vision',
                                child: Text(localOcr.supported
                                    ? '视觉模型（发送图片）'
                                    : '视觉模型（默认）')),
                            if (!localOcr.supported &&
                                _fields['imageBackend']!.text == 'localOcr')
                              const DropdownMenuItem(
                                  value: 'localOcr',
                                  enabled: false,
                                  child: Text('本地 OCR（当前平台不可用）')),
                          ],
                          onChanged: (value) {
                            if (value != null) {
                              setState(
                                  () => _fields['imageBackend']!.text = value);
                            }
                          },
                        ),
                        if (localOcr.supported) ...[
                          const SizedBox(height: 12),
                          const Text(
                              '本地 OCR 在设备上识字，翻译只发送文字及翻译配置。首次使用请点「下载／校验模型」，从 ModelScope 下载约 30 MB。识字可离线，翻译仍需 API。复杂排版可能漏字，识别失败时不会自动上传图片。'),
                          Text(_modelsReady
                              ? 'OCR 模型已下载（运行前再次校验）'
                              : '尚未下载完整 OCR 模型'),
                          Wrap(spacing: 8, children: [
                            OutlinedButton(
                                key: const Key('ocr-download'),
                                onPressed:
                                    _download != null ? null : _manageModels,
                                child: const Text('下载／校验模型')),
                            TextButton(
                                onPressed: _download != null
                                    ? null
                                    : () => _manageModels(remove: true),
                                child: const Text('删除模型')),
                            if (_download != null)
                              TextButton(
                                  onPressed: () => _download?.cancel(),
                                  child: const Text('取消下载')),
                          ]),
                          if (_download != null)
                            LinearProgressIndicator(value: _downloadProgress),
                        ],
                        const SizedBox(height: 20),
                        _field('baseUrl', 'API 地址', max: 400),
                        _field('apiKey', 'API Key（系统安全存储）', max: 1000),
                        _field('textModel', '文本模型',
                            max: 200, hint: '手动输入模型 ID，或点右侧列表按钮获取并选择。'),
                        _field('visionModel', '图片模型',
                            max: 200, hint: '仅视觉模式使用；本地 OCR 使用上方的文本模型。'),
                        _field('targetLang', '目标语言', max: 80),
                        _field('context', '作品背景', lines: 3, max: 500),
                        _field('glossary', '术语表',
                            lines: 4,
                            max: 3000,
                            hint: '每行填写：原文 = 固定译名。用于角色、技能和职业名称。'),
                        SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('沿用前文和角色译名'),
                            subtitle: const Text(
                                '翻译时向当前服务附带本作品前两页最多 6 组对白、同页前文和自动提取的译名。手动术语表优先。'),
                            value: _useContext,
                            onChanged: (v) => setState(() => _useContext = v)),
                        SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('在本机保留译文'),
                            subtitle: const Text(
                                '在应用目录明文保存原文、译文和框位，约 32 MB。重新打开时自动恢复，关闭后已有文件仍保留。'),
                            value: _savePages,
                            onChanged: (v) => setState(() => _savePages = v)),
                        Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton.icon(
                                icon: const Icon(Icons.delete_outline),
                                onPressed: _clearCache,
                                label: const Text('清空所有作品的本地译文'))),
                        const Divider(),
                        if (localOcr.supported)
                          DropdownButtonFormField<int>(
                            key: const Key('ocr-threads'),
                            isExpanded: true,
                            initialValue: _threads,
                            decoration: const InputDecoration(
                                labelText: '本地 OCR 线程数',
                                helperText: '只影响识字速度。线程越多，功耗和发热可能越高。',
                                helperMaxLines: 2),
                            items: [
                              const DropdownMenuItem(
                                  value: 0, child: Text('自动（最多 4 线程）')),
                              for (int n = 1; n <= 8; n++)
                                DropdownMenuItem(
                                    value: n, child: Text('$n 线程')),
                            ],
                            onChanged: (v) {
                              if (v != null) {
                                setState(() => _threads = v);
                              }
                            },
                          ),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<int>(
                          key: const Key('pretranslate-pages'),
                          isExpanded: true,
                          initialValue: _ahead,
                          decoration:
                              const InputDecoration(labelText: '每次预翻后续张数'),
                          items: [
                            for (int n = 1; n <= 20; n++)
                              DropdownMenuItem(value: n, child: Text('$n 张'))
                          ],
                          onChanged: (v) {
                            if (v != null) {
                              setState(() => _ahead = v);
                            }
                          },
                        ),
                        SwitchListTile.adaptive(
                          key: const Key('auto-retry'),
                          contentPadding: EdgeInsets.zero,
                          title: const Text('整页翻译自动优先重试'),
                          subtitle: const Text(
                              '临时加载或翻译失败时，每张最多自动补试一次，可能产生额外 API 费用。'),
                          value: _autoRetry,
                          onChanged: (v) => setState(() => _autoRetry = v),
                        ),
                        const Divider(),
                        Text('遮罩不透明度：${(_opacity * 100).round()}%'),
                        Slider(
                            value: _opacity,
                            min: .1,
                            max: 1,
                            divisions: 18,
                            onChanged: (v) => setState(() => _opacity = v)),
                        Text('译文字号：${_fontSize.round()}'),
                        Slider(
                            value: _fontSize,
                            min: 10,
                            max: 32,
                            divisions: 22,
                            onChanged: (v) => setState(() => _fontSize = v)),
                        Text('图片工具大小：${(_scale * 100).round()}%'),
                        Slider(
                            value: _scale,
                            min: .75,
                            max: 1.5,
                            divisions: 15,
                            onChanged: (v) => setState(() => _scale = v)),
                        const Text(
                            '自定义提示词（留空使用默认值；支持 {{targetLang}}）。输出格式和 Token 上限仍由应用控制。'),
                        const SizedBox(height: 16),
                        _field('textPrompt', '文本提示词', lines: 4, max: 3000),
                        _field('imagePrompt', '整图提示词', lines: 4, max: 3000),
                        _field('snippetPrompt', '框选提示词', lines: 4, max: 3000),
                        Wrap(spacing: 12, runSpacing: 8, children: [
                          FilledButton(
                              onPressed: _busy ? null : _save,
                              child: const Text('保存设置')),
                          OutlinedButton(
                              onPressed: _busy ? null : () => _save(test: true),
                              child: const Text('查询模型验证连接')),
                        ]),
                        if (_busy) const LinearProgressIndicator(),
                        if (_message != null)
                          Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: Text(_message!)),
                      ],
                    )),
              ),
      );
}
