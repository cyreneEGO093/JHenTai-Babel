// SPDX-License-Identifier: GPL-3.0-only
import 'dart:io';
import 'dart:ui' as ui;
import 'package:archive/archive_io.dart';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'translation_layout.dart';
import 'translation_models.dart';
import 'translation_settings.dart';

typedef ExportDestination = Future<bool> Function(File cbz);

Future<bool> saveTranslatedBook(File source) async {
  const name = 'JHenTai-Babel.cbz';
  if (Platform.isAndroid) {
    return await const MethodChannel('jhentai.babel/export')
            .invokeMethod<bool>('saveCbz', source.path) ??
        false;
  }
  final path = await FilePicker.platform.saveFile(
      dialogTitle: '导出已翻译页面',
      fileName: name,
      type: FileType.custom,
      allowedExtensions: ['cbz']);
  if (path == null) {
    return false;
  }
  final target = File(path.toLowerCase().endsWith('.cbz') ? path : '$path.cbz');
  // Avoid silently overwriting a book, including when the picker appends a suffix.
  try {
    await target.create(exclusive: true);
  } on FileSystemException {
    throw const TranslationFailure('目标已存在或无法写入，请另选文件名。');
  }
  try {
    await source.openRead().pipe(target.openWrite());
    return true;
  } catch (_) {
    if (await target.exists()) {
      await target.delete();
    }
    rethrow;
  }
}

/// Stages a complete archive before presenting a destination. Never writes back
/// to the source gallery. PNGs are added without a second compression pass.
Future<bool> exportTranslatedBook({
  required Map<int, List<TranslationBubble>> pages,
  required Future<ui.Image> Function(int, CancelToken) load,
  required TranslationSettings settings,
  required CancelToken token,
  required void Function(int, int) progress,
  ExportDestination save = saveTranslatedBook,
  Directory? temp,
}) async {
  if (pages.isEmpty) {
    throw const TranslationFailure('还没有已翻译的页面。');
  }
  if (pages.length > 65534) {
    throw const TranslationFailure('页数超过 CBZ 导出上限。');
  }
  final folder =
      await (temp ?? await getTemporaryDirectory()).createTemp('babel-cbz-');
  try {
    final file = File(folder.path + '/pages.cbz');
    final encoder = ZipFileEncoder()..create(file.path);
    var bytes = 0;
    try {
      final indices = pages.keys.toList()..sort();
      for (final i in indices) {
        if (token.isCancelled) {
          return false;
        }
        progress(i, indices.length);
        final image = await load(i, token);
        try {
          if (token.isCancelled) {
            return false;
          }
          final png = await renderTranslatedPage(image, pages[i]!, settings);
          if (token.isCancelled) {
            return false;
          }
          bytes += png.length + 256;
          if (bytes > 0xff000000) {
            throw const TranslationFailure('文件超过 CBZ 大小限制。');
          }
          final name = (i + 1).toString().padLeft(6, '0') + '.png';
          encoder.addArchiveFile(
              ArchiveFile(name, png.length, png)..compress = false);
        } finally {
          image.dispose();
        }
      }
    } finally {
      await encoder.close();
    }
    if (token.isCancelled) {
      return false;
    }
    return await save(file);
  } finally {
    if (await folder.exists()) {
      await folder.delete(recursive: true);
    }
  }
}
