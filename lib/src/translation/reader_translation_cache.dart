// SPDX-License-Identifier: GPL-3.0-only
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'dart:io';
import 'dart:ui';
import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'translation_models.dart';
import 'translation_settings.dart';

String translationIdentity(TranslationSettings settings) => sha256
    .convert(utf8.encode(jsonEncode(settings.toJson()
      ..remove('fontSize')
      ..remove('opacity')
      ..remove('toolScale')
      ..remove('ocrThreads')
      ..remove('pretranslatePages')
      ..remove('autoRetry')
      ..remove('savePages'))))
    .toString();

class StoredPage {
  final List<TranslationBubble> bubbles, original;
  final bool complete;
  StoredPage(List<TranslationBubble> bubbles, List<TranslationBubble> original,
      this.complete)
      : bubbles = List.of(bubbles),
        original = List.of(original);

  Map<String, dynamic> _encode(TranslationBubble b) => {
        's': b.original,
        't': b.translated,
        'names': b.terms,
        'r': [b.bounds.left, b.bounds.top, b.bounds.right, b.bounds.bottom],
        if (b.background != null) 'bg': b.background,
      };
  String encode() => jsonEncode({
        'v': 1,
        'done': complete,
        'boxes': bubbles.map(_encode).toList(),
        'raw': original.map(_encode).toList()
      });

  factory StoredPage.decode(String source) {
    final obj = jsonDecode(source);
    if (obj is! Map || obj['v'] != 1 || obj['done'] is! bool) {
      throw const FormatException();
    }
    List<TranslationBubble> read(dynamic entries) {
      if (entries is! List || entries.length > 500) {
        throw const FormatException();
      }
      return entries.map<TranslationBubble>((dynamic m) {
        final r = m['r'];
        if (r is! List ||
            r.length != 4 ||
            r.any((v) => v is! num || !v.isFinite || v < 0 || v > 1) ||
            r[0] >= r[2] ||
            r[1] >= r[3]) {
          throw const FormatException();
        }
        final b = TranslationBubble.fromResult(
            validText(m['s'], allowEmpty: true),
            validText(m['t']),
            Rect.fromLTRB(r[0].toDouble(), r[1].toDouble(), r[2].toDouble(),
                r[3].toDouble()),
            m['names']);
        return m['bg'] is int ? b.withBackground(m['bg']) : b;
      }).toList();
    }

    return StoredPage(read(obj['boxes']), read(obj['raw']), obj['done']);
  }
}

/// Serialized, replace-on-write files. No key, original image, account, gallery
/// URL, title or prompt is ever written into this store.
class ReaderTranslationCache {
  ReaderTranslationCache({this.root});
  final Directory? root;
  static Future<void> _tail = Future.value();
  static const _maxBytes = 32 * 1024 * 1024;
  static int _writes = 0;
  static final cleared = ValueNotifier(0);
  static int get generation => cleared.value;
  static Future<T> _serial<T>(Future<T> Function() action) {
    final run = _tail.then((_) => action());
    _tail = run.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return run;
  }

  Future<Directory> _directory() async =>
      Directory((root ?? await getApplicationSupportDirectory()).path +
          '/babel-pages-v1');
  Future<File> _file(String key) async => File((await _directory()).path +
      '/' +
      sha256.convert(utf8.encode(key)).toString() +
      '.json');

  Future<StoredPage?> read(String key) => _serial(() async {
        final file = await _file(key);
        if (!await file.exists()) {
          return null;
        }
        try {
          if (await file.length() > 2 * 1024 * 1024) {
            throw const FormatException();
          }
          return StoredPage.decode(await file.readAsString());
        } on FileSystemException {
          rethrow;
        } catch (_) {
          await file.delete();
          return null;
        }
      });

  Future<void> write(String key, StoredPage page, int epoch) =>
      _serial(() async {
        if (epoch != generation) {
          return;
        }
        final file = await _file(key);
        final bytes = utf8.encode(page.encode());
        if (bytes.length > 2 * 1024 * 1024 ||
            page.original.length > 500 ||
            page.bubbles.length > 500) {
          if (await file.exists()) {
            await file.delete();
          }
          throw const FileSystemException('页面太大');
        }
        await file.parent.create(recursive: true);
        final tmp = File(file.path + '.part');
        try {
          await tmp.writeAsBytes(bytes, flush: true);
          await tmp.rename(file.path);
        } finally {
          if (await tmp.exists()) {
            await tmp.delete();
          }
        }
        if (_writes++ % 8 == 0 || bytes.length > 128 * 1024) {
          await _trim(file.parent);
        }
      });
  Future<void> _trim(Directory dir) async {
    final files = <(File, FileStat)>[];
    await for (final f in dir.list(followLinks: false)) {
      if (f is File && f.path.endsWith('.json')) {
        files.add((f, await f.stat()));
      }
    }
    files.sort((a, b) => b.$2.modified.compareTo(a.$2.modified));
    var total = 0;
    for (final pair in files) {
      total += pair.$2.size;
      if (total > _maxBytes) {
        await pair.$1.delete();
      }
    }
  }

  Future<void> remove(String key) => _serial(() async {
        final file = await _file(key);
        if (await file.exists()) {
          await file.delete();
        }
      });
  Future<void> clear() {
    cleared.value++;
    return _serial(() async {
      final dir = await _directory();
      if (!await dir.exists()) {
        return;
      }
      await for (final f in dir.list(followLinks: false)) {
        if (f is File &&
            RegExp(r'[/\\][a-f0-9]{64}\.json(\.part)?$').hasMatch(f.path)) {
          await f.delete();
        }
      }
    });
  }
}

final readerTranslationCache = ReaderTranslationCache();
