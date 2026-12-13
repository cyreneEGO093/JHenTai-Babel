// SPDX-License-Identifier: GPL-3.0-only
part of 'local_ocr.dart';

/// Work at thumbnail scale. Pixel evidence is only needed for vertical manga.
/// A crop is an explicit request, so never filter even sound effects in it.
Future<List<OcrLine>> arrangeMangaLines(List<OcrLine> input, ui.Image image,
    {bool filterEffects = true}) async {
  final w = image.width, h = image.height;
  bool vertical(OcrLine line) =>
      line.bounds.height * h > line.bounds.width * w * 1.5;
  final columns = input.where(vertical).length;
  if (columns < 2 || columns * 2 < input.length) {
    return combineOcrLines(input, w, h);
  }
  final lines = filterEffects ? filterMangaEffects(input) : input;
  final merged = combineOcrLines(lines, w, h);
  if (merged.length < 2) {
    return merged;
  }

  final scale = math.min(1.0, 640 / math.max(w, h));
  final sw = math.max(1, (w * scale).round());
  final sh = math.max(1, (h * scale).round());
  final rec = ui.PictureRecorder();
  final canvas = ui.Canvas(rec)
    ..drawColor(const ui.Color(0xffffffff), ui.BlendMode.src);
  canvas.drawImageRect(
      image,
      ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      ui.Rect.fromLTWH(0, 0, sw.toDouble(), sh.toDouble()),
      ui.Paint()..filterQuality = ui.FilterQuality.low);
  final pic = rec.endRecording();
  ui.Image? thumbnail;
  try {
    thumbnail = await pic.toImage(sw, sh);
    final data = await thumbnail.toByteData();
    if (data == null) {
      return merged;
    }
    final rgba =
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    final map = _Gutters(sw, sh, rgba);
    return map.order(merged, 0, 0, sw, sh, 0);
  } finally {
    thumbnail?.dispose();
    pic.dispose();
  }
}

/// Avoid dropping short answers, names or repeated dialogue. Only suppress
/// repeated compact kana effects and low-confidence symbol fragments.
List<OcrLine> filterMangaEffects(List<OcrLine> input) {
  final sound =
      RegExp(r'^(カチャ|ガチャ|ドキ|ガタ|ゴゴ|バタ|キラ|ザワ|もぐ|パチ|ダダ|ガン|ドン)[ッっー〜～!！…]*$');
  final count = <String, int>{};
  for (final line in input) {
    final match = sound.firstMatch(line.text.trim());
    if (match != null) {
      count.update(match[1]!, (v) => v + 1, ifAbsent: () => 1);
    }
  }
  return input.where((line) {
    final text = line.text.trim();
    if (line.confidence < .8 &&
        RegExp(r'^[^\p{L}\p{N}]+$', unicode: true).hasMatch(text)) {
      return false;
    }
    final match = sound.firstMatch(text);
    return match == null || (count[match[1]] ?? 0) < 3;
  }).toList();
}

class _Gutters {
  final int width, height;
  final Uint8List rgba;
  _Gutters(this.width, this.height, this.rgba);

  /// Split on continuous white strips bordered by ink. Prefer rows so
  /// unrelated panels on the same side aren't read as a single column.
  int? _cut(List<OcrLine> lines, bool rows, int start, int end, int a, int b) {
    final span = b - a;
    if (span < 12 || end - start < 16) {
      return null;
    }
    final ink = List<int>.filled(end - start, 0);
    for (var i = start; i < end; i++) {
      var offset = (rows ? i * width + a : a * width + i) * 4;
      final step = rows ? 4 : width * 4;
      for (var j = a; j < b; j++, offset += step) {
        if (rgba[offset] < 231 ||
            rgba[offset + 1] < 231 ||
            rgba[offset + 2] < 231) {
          ink[i - start]++;
        }
      }
    }
    final maxInk = span * .012;
    int? best;
    var score = 0.0;
    for (int i = 1; i < ink.length - 1; i++) {
      if (ink[i] > maxInk) {
        continue;
      }
      final first = i;
      while (i < ink.length && ink[i] <= maxInk) {
        i++;
      }
      if (i >= ink.length) {
        break;
      }
      final cut = start + (first + i) ~/ 2;
      final coord = cut / (rows ? height : width);
      var before = false, after = false, crosses = false;
      for (final line in lines) {
        final box = line.bounds;
        final center = rows ? box.center.dy : box.center.dx;
        final extent = rows ? box.height : box.width;
        if ((center - coord).abs() < extent * .36) {
          crosses = true;
          break;
        }
        if (center < coord) {
          before = true;
        } else {
          after = true;
        }
      }
      if (crosses || !before || !after) {
        continue;
      }
      var low = 0, high = 0;
      for (int k = 0; k < 4; k++) {
        if (first - 1 - k >= 0) {
          low = math.max(low, ink[first - 1 - k]);
        }
        if (i + k < ink.length) {
          high = math.max(high, ink[i + k]);
        }
      }
      final strength = math.min(low, high) / span;
      if (strength < .14 || (i - first < 2 && strength < .4)) {
        continue;
      }
      final candidate = strength * math.min(6, i - first);
      if (candidate > score) {
        score = candidate;
        best = cut;
      }
    }
    return best;
  }

  List<OcrLine> order(
      List<OcrLine> lines, int x, int y, int right, int bottom, int depth) {
    if (lines.length < 2 || depth >= 12) {
      return lines;
    }
    final row = _cut(lines, true, y, bottom, x, right);
    if (row != null) {
      bool above(OcrLine l) => l.bounds.center.dy * height < row;
      return [
        ...order(lines.where(above).toList(), x, y, right, row, depth + 1),
        ...order(lines.where((l) => !above(l)).toList(), x, row, right, bottom,
            depth + 1),
      ];
    }
    final column = _cut(lines, false, x, right, y, bottom);
    if (column != null) {
      bool left(OcrLine l) => l.bounds.center.dx * width < column;
      return [
        ...order(lines.where((l) => !left(l)).toList(), column, y, right,
            bottom, depth + 1),
        ...order(lines.where(left).toList(), x, y, column, bottom, depth + 1),
      ];
    }
    // No reliable panel border. Anchor the band at its first line rather
    // than using a non-transitive "approximately equal" sort comparator.
    final result = <OcrLine>[];
    final pending = [...lines]
      ..sort((a, b) => a.bounds.top.compareTo(b.bounds.top));
    while (pending.isNotEmpty) {
      final first = pending.removeAt(0);
      final band = [first];
      pending.removeWhere((line) {
        if (line.bounds.top - first.bounds.top >
            .48 * math.min(first.bounds.height, line.bounds.height)) {
          return false;
        }
        band.add(line);
        return true;
      });
      result.addAll(band
        ..sort((a, b) => b.bounds.center.dx.compareTo(a.bounds.center.dx)));
    }
    return result;
  }
}
