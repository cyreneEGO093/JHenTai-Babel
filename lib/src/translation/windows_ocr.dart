// SPDX-License-Identifier: GPL-3.0-only
part of 'local_ocr.dart';

Future<Map<Object?, Object?>> _windowsStatus() async {
  final root = await getApplicationSupportDirectory();
  final dir = Directory('${root.path}/bilingual-ocr-v1');
  bool ready = true;
  for (final asset in localOcrAssets) {
    final file = File('${dir.path}/${asset.name}');
    if (!await file.exists() || await file.length() != asset.bytes) {
      ready = false;
    }
  }
  return {'directory': dir.path, 'ready': ready};
}

// Hash the exact bytes sent to the worker, outside the UI isolate.
Future<List<Uint8List>> _readVerifiedModels(String dir) =>
    Isolate.run(() async {
      final result = <Uint8List>[];
      for (final asset in localOcrAssets) {
        final file = File('$dir/${asset.name}');
        if (!await file.exists() || await file.length() != asset.bytes) {
          throw const TranslationFailure('本地 OCR 模型缺失，请重新下载。');
        }
        final data = await file.readAsBytes();
        if (data.length != asset.bytes ||
            sha256.convert(data).toString() != asset.hash) {
          throw const TranslationFailure('OCR 模型校验失败，请删除模型并重新下载。');
        }
        result.add(data);
      }
      return result;
    });

/// One process per page. Reuse both sessions for tiles, terminate on cancellation.
/// A binary pipe keeps model paths, credentials and image data off the command line.
class _WindowsOcr {
  final CancelToken token;
  final int threads;
  Process? _process;
  StreamIterator<String>? _lines;
  _WindowsOcr(this.token, this.threads);

  Future<void> _start() async {
    final status = await _windowsStatus();
    final weights = await _readVerifiedModels(status['directory'] as String);
    checkOcrCancellation(token);
    final worker = File(
        '${File(Platform.resolvedExecutable).parent.path}/ocr/BabelOcr.exe');
    if (!await worker.exists()) {
      throw const TranslationFailure('找不到 Windows OCR 组件，请完整解压发行包。');
    }
    final p = await Process.start(worker.absolute.path, ['$threads'],
        workingDirectory: worker.parent.path,
        includeParentEnvironment: false,
        environment: {
          if (Platform.environment.containsKey('SystemRoot'))
            'SystemRoot': Platform.environment['SystemRoot']!
        });
    _process = p;
    unawaited(p.stderr.drain<void>());
    _lines = StreamIterator(
        p.stdout.transform(utf8.decoder).transform(const LineSplitter()));
    unawaited(p.stdin.done.then<void>((_) {}, onError: (Object _) {}));
    unawaited(token.whenCancel.then<void>((_) {
      _process?.kill();
    }));
    checkOcrCancellation(token);
    for (final data in weights) {
      p.stdin.add(data);
      await p.stdin.flush();
    }
  }

  Future<Object> _tile(ui.Image image) async {
    if (_process == null) {
      await _start();
    }
    checkOcrCancellation(token);
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) {
      throw const TranslationFailure('无法读取 OCR 图片。');
    }
    final header = ByteData(8)
      ..setUint32(0, image.width, Endian.little)
      ..setUint32(4, image.height, Endian.little);
    final sink = _process!.stdin;
    sink.add(header.buffer.asUint8List());
    sink.add(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
    await sink.flush();
    if (await _lines!.moveNext()) {
      final value = jsonDecode(_lines!.current);
      if (value is List) {
        return value;
      }
      if (value is Map && value['error'] == 'dense') {
        throw const TranslationFailure('文字行过多，请框选较小区域。');
      }
    }
    throw const TranslationFailure('Windows 本地 OCR 运行失败，请检查模型或框选重试。');
  }

  Future<Object> tile(ui.Image image) async {
    try {
      return await _tile(image).timeout(const Duration(seconds: 90));
    } on TranslationFailure {
      rethrow;
    } on TimeoutException {
      throw const TranslationFailure('本地 OCR 超时，请尝试框选较小区域。');
    } catch (_) {
      checkOcrCancellation(token);
      throw const TranslationFailure('无法运行 Windows OCR 组件，请检查模型和安装文件。');
    }
  }

  Future<void> close() async {
    final process = _process;
    _process = null;
    if (process == null) {
      return;
    }
    try {
      await process.stdin.close().timeout(const Duration(seconds: 1));
      await process.exitCode.timeout(const Duration(seconds: 2));
    } catch (_) {
      process.kill();
    } finally {
      await _lines?.cancel();
    }
  }
}
