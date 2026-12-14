// SPDX-License-Identifier: GPL-3.0-only
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'image_preprocessor.dart';
import 'dialogue_groups.dart';
import 'reader_translation_cache.dart';
import 'translation_layout.dart';
import 'translation_export.dart';
import 'translation_client.dart';
import 'translation_models.dart';
import 'translation_settings.dart';
import 'translation_store.dart';
import 'translation_widgets.dart';
import 'local_ocr.dart';

typedef ReaderImageLoader = Future<ui.Image> Function(
    int index, CancelToken token);

typedef ReaderImageMode = ({String backend, String model});

class ReaderTranslationPage {
  List<TranslationBubble> bubbles = [];
  List<TranslationBubble> original = [];
  bool translated = false;
  bool visible = true;
  bool combineNearby = true;

  List<TranslationBubble> get displayBubbles =>
      combineNearby ? groupDialogue(bubbles) : bubbles;
}

/// Owns text results for one reading session, never a cache of decoded images.
class ReaderTranslationController extends ChangeNotifier {
  final int pageCount;
  final String workId;
  final ReaderTranslationCache cache;
  final ReaderImageLoader loadImage;
  final TranslationClient client;
  final TranslationSettings Function() settings;
  final Future<void> Function() ensureSettings;
  final Map<int, ReaderTranslationPage> _pages = {};
  // The reader may contain a mix of OCR and vision pages. A method switch
  // changes the active variant without overwriting the other method's edits.
  final _alternates = <(int, ReaderImageMode), ReaderTranslationPage>{};
  final _pageModes = <int, ReaderImageMode>{};
  ReaderImageMode? _readingMode;
  String? _lastVisionModel;
  String get suggestedVisionModel => _lastVisionModel ?? settings().visionModel;
  final Map<int, int> _revisions = {};
  final Map<int, ReaderImageSurface> _surfaces = {};
  final bool _listenSettings;
  int activeIndex;
  int? selectedBubble;
  bool editing = false;
  bool selecting = false;
  bool busy = false;
  bool batching = false;
  bool exporting = false;
  bool savingFile = false;
  int completed = 0;
  final _failedThisRun = <int>{};
  int get failed => _failedThisRun.length;
  final _errors = <int, String>{};
  final _priority = <int>{};
  int? _retrying;
  bool _wholeBook = false;
  String? lastRecovery;
  int get failureCount => _errors.length;
  String? get failureSummary {
    if (_errors.isEmpty) {
      return null;
    }
    final pages = _errors.keys.take(5).map((i) => i + 1).join('、');
    final last = _errors.keys.last;
    return '失败页 $pages${failureCount > 5 ? '…' : ''} · 第 ${last + 1} 张${_errors[last]}';
  }

  bool get canRetry =>
      !_disposed &&
      (!busy || (_wholeBook && !_cancelRequested)) &&
      _errors.keys.any((i) => i != _retrying && !_priority.contains(i));

  Future<void> retryFailed() async {
    if (!canRetry) {
      return;
    }
    if (!busy) {
      await translate(retryOnly: true);
      return;
    }
    _priority.addAll(_errors.keys.where((i) => i != _retrying));
    changed();
  }

  void _forgetError(int index, {bool recovered = false}) {
    final reason = _errors.remove(index);
    _failedThisRun.remove(index);
    _priority.remove(index);
    if (recovered && reason != null) {
      lastRecovery = '已补译第 ${index + 1} 张（原失败阶段为$reason）';
    }
  }

  bool _canAutoRetry(Object error, String stage) {
    if (error is TranslationFailure) {
      final code = error.status;
      return code == 408 ||
          (code != null && code >= 500 && code < 600) ||
          (code == null && error.retryable);
    }
    return error is TimeoutException || stage == '图片加载';
  }

  int skipped = 0;
  String? status;
  CancelToken? _token;
  bool _disposed = false;
  bool _cancelRequested = false;
  String _fingerprint = '';
  bool _wasSaving = false;

  ReaderTranslationController(
      {required this.pageCount,
      this.workId = '',
      ReaderTranslationCache? cache,
      required this.loadImage,
      this.activeIndex = 0,
      TranslationClient? client,
      TranslationSettings Function()? settings,
      Future<void> Function()? ensureSettings})
      : cache = cache ?? readerTranslationCache,
        client = client ?? translationClient,
        settings = settings ?? (() => translationStore.settings),
        ensureSettings = ensureSettings ?? translationStore.load,
        _listenSettings = settings == null {
    ReaderTranslationCache.cleared.addListener(_cleared);
    if (_listenSettings) {
      _fingerprint = _settingsFingerprint();
      _wasSaving = _saving;
      translationStore.addListener(_settingsChanged);
    }
  }

  ReaderTranslationPage page(int index) =>
      _pages.putIfAbsent(index, ReaderTranslationPage.new);
  ReaderTranslationPage get current => page(activeIndex);
  ReaderImageSurface? get activeSurface => _surfaces[activeIndex];
  void changed() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  ReaderImageMode get _defaultMode {
    final config = settings();
    return (
      backend: config.imageBackend,
      model: config.imageBackend == 'vision'
          ? config.visionModel
          : config.textModel
    );
  }

  ReaderImageMode modeFor(int index) =>
      _pageModes[index] ?? _readingMode ?? _defaultMode;

  bool get hasPageMode => _pageModes.containsKey(activeIndex);
  bool get hasReadingMode => _readingMode != null;

  // Include exceptions on other pages in the notice, even when the visible
  // page uses OCR. Only count routes, without loading pages or touching disk.
  int visionPages(int start, int count) {
    final vision = (_readingMode ?? _defaultMode).backend == 'vision';
    var result = vision ? count : 0;
    for (final entry in _pageModes.entries) {
      if (entry.key >= start &&
          entry.key < start + count &&
          (entry.value.backend == 'vision') != vision) {
        result += vision ? -1 : 1;
      }
    }
    return result;
  }

  TranslationSettings _configFor(int index) {
    final mode = modeFor(index);
    return mode == _defaultMode
        ? settings()
        : settings().forImages(backend: mode.backend, model: mode.model);
  }

  void switchImageMode(ReaderImageMode mode, {required bool wholeReading}) {
    if (_disposed ||
        busy ||
        (mode.backend != 'localOcr' && mode.backend != 'vision')) {
      return;
    }
    if (mode.backend == 'vision' &&
        (mode.model.trim().isEmpty || mode.model.length > 200)) {
      status = '请先选择支持图片输入的模型。';
      changed();
      return;
    }
    if (mode.backend == 'vision') {
      _lastVisionModel = mode.model;
    }
    _flushEdits();
    final indices = <int>{
      activeIndex,
      if (wholeReading) ..._pages.keys,
      if (wholeReading) ..._restored,
      if (wholeReading) ..._surfaces.keys,
      if (wholeReading) ..._alternates.keys.map((entry) => entry.$1)
    };
    final old = {for (final index in indices) index: modeFor(index)};
    if (wholeReading) {
      _readingMode = mode == _defaultMode ? null : mode;
      _pageModes.clear();
    } else if (mode == (_readingMode ?? _defaultMode)) {
      _pageModes.remove(activeIndex);
    } else {
      _pageModes[activeIndex] = mode;
    }
    for (final index in indices) {
      final previous = old[index]!;
      if (previous == mode) {
        continue;
      }
      _revisions[index] = (_revisions[index] ?? 0) + 1;
      final page = _pages.remove(index);
      if (page != null && (page.translated || page.original.isNotEmpty)) {
        _alternates[(index, previous)] = page;
      }
      _restored.remove(index);
      final saved = _alternates.remove((index, mode));
      if (saved != null) {
        _pages[index] = saved;
        _restored.add(index);
      } else if (index == activeIndex || _surfaces.containsKey(index)) {
        unawaited(restore(index));
      }
    }
    editing = selecting = false;
    selectedBubble = null;
    lastRecovery = null;
    status = null;
    changed();
  }

  String _pageKey(int index) => jsonEncode(
      [workId, pageCount, translationIdentity(_configFor(index)), index]);
  bool get _saving => workId.isNotEmpty && settings().savePages;
  final _restored = <int>{};
  final _pending = <int, Timer>{};
  int _session = 0;
  String? cacheWarning;

  void _flushEdits() {
    for (final i in _pending.keys.toList()) {
      unawaited(_persist(i));
    }
  }

  void _cleared() {
    _session++;
    for (final timer in _pending.values) {
      timer.cancel();
    }
    _pending.clear();
    _restored.clear();
    _pages.clear();
    _alternates.clear();
    _errors.clear();
    _priority.clear();
    _failedThisRun.clear();
    lastRecovery = null;
    selectedBubble = null;
    cacheWarning = null;
    if (_token != null) {
      cancel();
    }
    changed();
  }

  Future<void> restore(int index) async {
    if (_disposed || workId.isEmpty || index < 0 || index >= pageCount) {
      return;
    }
    await ensureSettings();
    if (_disposed || !_saving || _restored.contains(index)) {
      return;
    }
    final session = _session;
    final rev = _revisions[index];
    final key = _pageKey(index);
    try {
      final entry = await cache.read(key);
      if (_disposed ||
          session != _session ||
          _revisions[index] != rev ||
          !_saving ||
          key != _pageKey(index) ||
          !_restored.add(index)) {
        return;
      }
      if (entry != null) {
        final state = page(index);
        state.bubbles = entry.bubbles;
        state.original = entry.original;
        state.translated = entry.complete;
        changed();
      }
    } catch (_) {
      cacheWarning = '无法读取本地译文，请检查可用空间。';
      changed();
    }
  }

  Future<void> _persist(int index, {bool remove = false}) async {
    _pending.remove(index)?.cancel();
    if (!_saving) {
      return;
    }
    _restored.add(index);
    final key = _pageKey(index);
    final state = _pages[index];
    try {
      if (remove) {
        await cache.remove(key);
      } else if (state != null &&
          (state.translated || state.original.isNotEmpty)) {
        await cache.write(
            key,
            StoredPage(state.bubbles, state.original, state.translated),
            ReaderTranslationCache.generation);
      }
    } catch (_) {
      cacheWarning = remove ? '未能移除本地副本。' : '译文仅保留在本次阅读中，写入缓存失败。';
      changed();
    }
  }

  Future<TranslationSettings> _dialogue(
      int index, TranslationSettings config) async {
    if (!config.useContext || index == 0) {
      return config;
    }
    final session = _session;
    final recent = <List<String>>[];
    String brief(String s) => String.fromCharCodes(s.runes.take(80));
    for (int i = index - 2; i < index; i++) {
      if (i < 0) {
        continue;
      }
      await restore(i);
      if (_disposed || session != _session) {
        return config;
      }
      for (final b in _pages[i]?.bubbles ?? const <TranslationBubble>[]) {
        if (b.original.isNotEmpty) {
          recent.add([brief(b.original), brief(b.translated)]);
        }
      }
    }
    final names = <String, String>{};
    final fixed = config.glossary
        .split('\n')
        .map((s) => s.split('=').first.trim())
        .toSet();
    // Skip future pages even if the reader has already visited them.
    final earlier = _pages.keys.where((i) => i < index).toList()..sort();
    for (final i in earlier) {
      for (final b in _pages[i]!.bubbles) {
        for (final e in b.terms.entries) {
          if (!fixed.contains(e.key)) {
            names.putIfAbsent(e.key, () => e.value);
          }
        }
        if (names.length >= 32) {
          break;
        }
      }
      if (names.length >= 32) {
        break;
      }
    }
    if (names.isEmpty && recent.isEmpty) {
      return config;
    }
    return config.forDialogue(jsonEncode({
      'names': Map.fromEntries(names.entries.take(32)),
      'pairs': recent.length <= 6 ? recent : recent.sublist(recent.length - 6)
    }));
  }

  String _settingsFingerprint() => translationIdentity(settings());

  void _settingsChanged() {
    final next = _settingsFingerprint();
    final configChanged = next != _fingerprint;
    final storageChanged = _saving != _wasSaving;
    _wasSaving = _saving;
    _fingerprint = next;
    if (configChanged) {
      _pageModes.clear();
      _readingMode = null;
      _lastVisionModel = null;
      _cleared();
    } else if (storageChanged) {
      // A storage preference is not a translation change. Keep the current
      // session and never replace fresh edits with older entries on disk.
      _session++;
      _restored.clear();
      _flushEdits();
      if (_saving) {
        for (final entry in _pages.entries) {
          if (entry.value.translated || entry.value.original.isNotEmpty) {
            unawaited(_persist(entry.key));
          }
        }
      }
    }
    if (_saving && (configChanged || storageChanged)) {
      for (final index in _surfaces.keys) {
        unawaited(restore(index));
      }
    }
    changed();
  }

  void attach(int index, ReaderImageSurface surface) {
    _surfaces[index] = surface;
    unawaited(restore(index));
  }

  void detach(int index, ReaderImageSurface surface) {
    if (identical(_surfaces[index], surface)) {
      _surfaces.remove(index);
    }
  }

  void activate(int index) {
    if (index == activeIndex || index < 0 || index >= pageCount) {
      return;
    }
    activeIndex = index;
    unawaited(restore(index));
    selectedBubble = null;
    selecting = false;
    changed();
  }

  void select(int index, int bubble) {
    activate(index);
    selectedBubble = bubble;
    changed();
  }

  void toggleEditing() {
    editing = !editing;
    selecting = false;
    current.visible = true;
    changed();
  }

  void toggleSelection() {
    if (!selecting && activeSurface?.box()?.hasSize != true) {
      status = '请等待当前图片显示后再框选。';
      changed();
      return;
    }
    selecting = !selecting;
    editing = false;
    changed();
  }

  void toggleNearby() {
    current.combineNearby = !current.combineNearby;
    current.visible = true;
    selectedBubble = null;
    changed();
  }

  void toggleVisible() {
    current.visible = !current.visible;
    editing = false;
    changed();
  }

  void resetBounds() {
    current.bubbles = List.of(current.original);
    unawaited(_persist(activeIndex));
    selectedBubble = null;
    changed();
  }

  /// Invalidate this page in the current run without stopping other pages.
  void discardCurrent() {
    _revisions[activeIndex] = (_revisions[activeIndex] ?? 0) + 1;
    _pages.remove(activeIndex);
    _forgetError(activeIndex);
    unawaited(_persist(activeIndex, remove: true));
    selectedBubble = null;
    editing = false;
    selecting = false;
    status = '已清空当前图片的译文和框位；再次翻译将重新请求 API。';
    changed();
  }

  void deleteSelected() {
    final index = selectedBubble;
    if (index == null || index >= current.bubbles.length) {
      return;
    }
    current.bubbles = List.of(current.bubbles)..removeAt(index);
    unawaited(_persist(activeIndex));
    selectedBubble = null;
    changed();
  }

  void changeBounds(int index, int bubble, Rect bounds) {
    final items = page(index).bubbles;
    if (bubble < 0 || bubble >= items.length) {
      return;
    }
    items[bubble] = items[bubble].withBounds(bounds);
    if (_saving) {
      _pending.remove(index)?.cancel();
      _pending[index] =
          Timer(const Duration(milliseconds: 300), () => _persist(index));
    }
    changed();
  }

  Future<void> exportBook({ExportDestination save = saveTranslatedBook}) async {
    if (busy || _disposed) {
      return;
    }
    exporting = busy = true;
    _cancelRequested = false;
    selecting = editing = false;
    status = '正在查找已翻译页面…';
    changed();
    try {
      await ensureSettings();
      if (_disposed || _cancelRequested) {
        return;
      }
      final token = _token = CancelToken();
      final pages = <int, List<TranslationBubble>>{};
      for (int i = 0; i < pageCount; i++) {
        if (_saving) {
          await restore(i);
        }
        if (token.isCancelled || _disposed) {
          return;
        }
        final state = _pages[i];
        if (state != null && state.bubbles.isNotEmpty) {
          pages[i] = List.of(state.displayBubbles);
        }
      }
      final ok = await exportTranslatedBook(
        pages: pages,
        token: token,
        settings: settings(),
        load: (index, token) async =>
            _surfaces[index]?.snapshot() ?? await loadImage(index, token),
        progress: (index, total) {
          status = '正在导出第 ' + (index + 1).toString() + ' 页，共 $total 张';
          changed();
        },
        save: (file) async {
          if (_disposed || token.isCancelled) {
            return false;
          }
          savingFile = true;
          status = '请选择 CBZ 保存位置。';
          changed();
          return save(file);
        },
      );
      if (!token.isCancelled) {
        status = ok ? '已导出 ' + pages.length.toString() + ' 张译图。' : '已取消导出。';
      }
    } catch (e) {
      if (!_cancelRequested) {
        status = e is TranslationFailure ? e.message : '导出失败，请检查原图、文件权限和可用空间。';
      }
    } finally {
      _token = null;
      savingFile = exporting = busy = false;
      changed();
    }
  }

  void cancel() {
    _cancelRequested = true;
    _token?.cancel();
    selecting = false;
    if (busy) {
      status = exporting ? '已停止导出。' : '已停止；已完成的译文会保留。';
    }
    changed();
  }

  Future<void> translate(
      {Rect? crop,
      bool all = false,
      int ahead = 0,
      bool retryOnly = false}) async {
    if (busy || _disposed) {
      return;
    }
    // Loading settings can invalidate existing translations, before a new token exists.
    busy = true;
    _cancelRequested = false;
    final requestedIndex = activeIndex;
    final revisions = Map<int, int>.of(_revisions);
    bool valid(int index) =>
        (_revisions[index] ?? 0) == (revisions[index] ?? 0);
    changed();
    CancelToken? token;
    try {
      await ensureSettings();
      if (_disposed || _cancelRequested) {
        return;
      }
      final preferences = settings();
      final validated = <ReaderImageMode>{};
      final batch = all || ahead > 0 || retryOnly;
      _wholeBook = all;
      _failedThisRun.clear();
      if (all) {
        _errors.clear();
        lastRecovery = null;
      }
      token = CancelToken();
      _token = token;
      batching = batch;
      selecting = false;
      completed = 0;
      skipped = 0;
      final targets = retryOnly
          ? (_errors.keys.toList()..sort())
          : all
              ? List.generate(pageCount, (i) => i)
              : ahead > 0
                  ? [
                      for (int i = requestedIndex + 1;
                          i <
                              math.min(
                                  pageCount,
                                  requestedIndex +
                                      1 +
                                      math.min(ahead,
                                          preferences.pretranslatePages));
                          i++)
                        i
                    ]
                  : [requestedIndex];
      var cursor = 0;
      int? progressPage;
      OcrPageProgress? progress;
      while (cursor < targets.length || _priority.isNotEmpty) {
        final priority = _priority.isNotEmpty;
        final index = priority ? _priority.first : targets[cursor++];
        _priority.remove(index);
        if (index != progressPage) {
          progressPage = index;
          progress = null;
        }
        _retrying = priority || retryOnly ? index : null;
        final label = _retrying == null ? '正在翻译' : '优先重试';
        if (token.isCancelled || _disposed) {
          break;
        }
        if (!valid(index)) {
          skipped++;
          continue;
        }
        await restore(index);
        if (token.isCancelled || _disposed) {
          break;
        }
        if (!valid(index)) {
          skipped++;
          continue;
        }
        if (crop == null && page(index).translated) {
          if (!batch) {
            page(index).visible = true;
            status = '已复用译文。清空后可重新翻译。';
          }
          _forgetError(index, recovered: true);
          completed++;
          continue;
        }
        final mode = modeFor(index);
        final config = _configFor(index);
        if (!validated.contains(mode)) {
          config.validate(requireKey: true);
          if (config.imageBackend == 'localOcr' &&
              (!localOcr.supported ||
                  (await localOcr.status())['ready'] != true)) {
            throw const TranslationFailure('请在翻译设置中先下载本地 OCR 模型。');
          }
          validated.add(mode);
        }
        final active = await _dialogue(index, config);
        if (token.isCancelled || _disposed) {
          break;
        }
        if (!valid(index)) {
          skipped++;
          continue;
        }
        final progressLabel = '$label第 ${index + 1} / $pageCount 张';
        status = progressLabel;
        var stage = '图片加载';
        changed();
        ui.Image? pixels;
        try {
          pixels = _surfaces[index]?.snapshot();
          pixels ??= await loadImage(index, token);
          if (token.isCancelled) {
            throw token.cancelError!;
          }
          final palette = await PagePalette.sample(pixels);
          if (token.isCancelled || _disposed) {
            break;
          }
          List<TranslationBubble> result;
          if (config.imageBackend == 'localOcr') {
            stage = '本地识别';
            final lines = await localOcr.recognize(pixels, token,
                crop: crop, threads: config.ocrThreads, progress: (message) {
              if (!token!.isCancelled && !_disposed) {
                status = batch ? '$progressLabel · $message' : message;
                changed();
              }
            });
            if (token.isCancelled) {
              throw token.cancelError!;
            }
            if (!valid(index)) {
              skipped++;
              continue;
            }
            pixels.dispose();
            pixels = null;
            stage = '文本翻译';
            status =
                batch ? '$progressLabel · 文本翻译（图片不上传）' : '正在翻译识别出的文字（图片不上传）';
            changed();
            if (all && config.autoRetry) {
              progress ??= OcrPageProgress();
            }
            result = await client.ocrText(lines, active,
                cancelToken: token, progress: progress);
          } else {
            stage = '图片压缩';
            final prepared = await prepareTranslationImage(pixels, crop: crop);
            pixels.dispose();
            pixels = null;
            if (token.isCancelled) {
              throw token.cancelError!;
            }
            if (!valid(index)) {
              skipped++;
              continue;
            }
            stage = '视觉翻译';
            result = await client.image(prepared.dataUrl, active,
                crop: crop, cancelToken: token);
          }
          if (token.isCancelled || _disposed) {
            break;
          }
          if (!valid(index)) {
            skipped++;
            continue;
          }
          if (palette != null) {
            result = [
              for (final item in result)
                item.withBackground(palette.background(item.bounds))
            ];
          }
          final state = page(index);
          state.bubbles = crop == null ? result : [...state.bubbles, ...result];
          state.original =
              crop == null ? List.of(result) : [...state.original, ...result];
          state.translated = crop == null || state.translated;
          state.visible = true;
          if (activeIndex == index) {
            selectedBubble = null;
          }
          await _persist(index);
          if (token.isCancelled || _disposed) {
            break;
          }
          if (crop == null) {
            _forgetError(index, recovered: true);
          }
          completed++;
          if (!batch) {
            status = result.isEmpty ? '未识别到文字。' : '图片翻译完成。';
          }
        } catch (error) {
          if (token.isCancelled || _disposed) {
            break;
          }
          if (!valid(index)) {
            skipped++;
            continue;
          }
          _failedThisRun.add(index);
          status =
              error is TranslationFailure ? error.message : '翻译失败，请检查图片和网络后重试。';
          if (crop == null) {
            _errors.remove(index);
            _errors[index] = '$stage · $status';
            if (all &&
                !priority &&
                config.autoRetry &&
                _canAutoRetry(error, stage)) {
              _priority.add(index);
            }
          }
          if (!batch ||
              ahead > 0 ||
              (error is TranslationFailure &&
                  [401, 402, 403, 404].contains(error.status))) {
            break;
          }
        } finally {
          pixels?.dispose();
        }
        changed();
      }
      if (ahead > 0 && !token.isCancelled && failed == 0) {
        status = "预翻译完成，共 $completed 张。";
      }
      if (retryOnly &&
          !token.isCancelled &&
          completed + failed + skipped == targets.length &&
          failed == 0) {
        status = '补译完成，共 $completed 张。';
      }
      if (all &&
          !token.isCancelled &&
          completed + failed + skipped == pageCount) {
        status =
            '整页翻译完成：成功 $completed 张，失败 $failed 张，跳过 $skipped 张。再次点击可翻译未完成图片。';
      }
    } catch (error) {
      if (!_disposed && token?.isCancelled != true) {
        status = translationError(error);
      }
    } finally {
      busy = false;
      batching = false;
      _wholeBook = false;
      _retrying = null;
      _priority.clear();
      _token = null;
      changed();
    }
  }

  @override
  void dispose() {
    ReaderTranslationCache.cleared.removeListener(_cleared);
    _flushEdits();
    _disposed = true;
    _token?.cancel();
    if (_listenSettings) {
      translationStore.removeListener(_settingsChanged);
    }
    _surfaces.clear();
    _pages.clear();
    _alternates.clear();
    super.dispose();
  }
}

class ReaderImageSurface {
  final ui.Image Function() snapshot;
  final RenderBox? Function() box;
  ReaderImageSurface({required this.snapshot, required this.box});
}

class ReaderTranslationScope extends InheritedWidget {
  final ReaderTranslationController controller;
  const ReaderTranslationScope(
      {super.key, required this.controller, required super.child});
  static ReaderTranslationController? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<ReaderTranslationScope>()
      ?.controller;
  @override
  bool updateShouldNotify(ReaderTranslationScope oldWidget) =>
      controller != oldWidget.controller;
}

/// Coordinates are normalized to the untransformed image; clamp without moving the opposite corner.
Rect editTranslationBounds(Rect start, Offset delta, {required bool resize}) {
  if (resize) {
    return Rect.fromLTWH(
        start.left,
        start.top,
        (start.width + delta.dx)
            .clamp(.015.clamp(0.0, 1 - start.left), 1 - start.left),
        (start.height + delta.dy)
            .clamp(.015.clamp(0.0, 1 - start.top), 1 - start.top));
  }
  return Rect.fromLTWH(
      (start.left + delta.dx).clamp(0, 1 - start.width),
      (start.top + delta.dy).clamp(0, 1 - start.height),
      start.width,
      start.height);
}
