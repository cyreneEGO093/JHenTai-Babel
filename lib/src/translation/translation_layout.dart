// SPDX-License-Identifier: GPL-3.0-only
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'translation_models.dart';
import 'translation_settings.dart';

/// Retain a small, short-lived palette, never the full frame across API calls.
class PagePalette {
  final int width, height;
  final Uint8List rgba;
  PagePalette._(this.width, this.height, this.rgba);

  static Future<PagePalette?> sample(ui.Image image) async {
    final scale = math.min(1.0, 448 / math.max(image.width, image.height));
    final w = math.max(1, (image.width * scale).round());
    final h = math.max(1, (image.height * scale).round());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..drawColor(Colors.white, BlendMode.src);
    canvas.drawImageRect(
        image,
        Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        Paint()..filterQuality = FilterQuality.low);
    final picture = recorder.endRecording();
    ui.Image? thumb;
    try {
      thumb = await picture.toImage(w, h);
      final data = await thumb.toByteData();
      return data == null
          ? null
          : PagePalette._(w, h,
              data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
    } catch (_) {
      return null;
    } finally {
      thumb?.dispose();
      picture.dispose();
    }
  }

  int background(Rect r) {
    // Favour the common colour inside the edges. Black ink in the centre
    // should not turn a white speech balloon grey.
    final bins = <int, List<int>>{};
    for (int y = 0; y < 13; y++) {
      for (int x = 0; x < 13; x++) {
        if (x > 2 && x < 10 && y > 2 && y < 10) {
          continue;
        }
        final col = ((r.left + (x + .5) * r.width / 13) * width)
            .floor()
            .clamp(0, width - 1);
        final row = ((r.top + (y + .5) * r.height / 13) * height)
            .floor()
            .clamp(0, height - 1);
        final i = 4 * (row * width + col);
        final red = rgba[i], green = rgba[i + 1], blue = rgba[i + 2];
        final key = (red >> 5) * 64 + (green >> 5) * 8 + (blue >> 5);
        final bin = bins.putIfAbsent(key, () => [0, 0, 0, 0]);
        bin[0]++;
        bin[1] += red;
        bin[2] += green;
        bin[3] += blue;
      }
    }
    final best = bins.values.reduce((a, b) => a[0] >= b[0] ? a : b);
    int channel(int i) => (best[i] / best.first).round();
    return 0xff000000 | (channel(1) << 16) | (channel(2) << 8) | channel(3);
  }
}

Rect bubbleRect(TranslationBubble b, Size size) => Rect.fromLTWH(
    b.bounds.left * size.width,
    b.bounds.top * size.height,
    b.bounds.width * size.width,
    b.bounds.height * size.height);

class DialogueLayout {
  final Color mask;
  final double radius;
  final TextStyle style;
  final TextDirection direction;
  final double padding;
  DialogueLayout._(
      this.mask, this.radius, this.style, this.direction, this.padding);

  factory DialogueLayout(
      TranslationBubble b, Size size, TranslationSettings settings,
      {double scale = 1}) {
    final background = Color(b.background ?? 0xffffffff);
    final foreground =
        background.computeLuminance() > .179 ? Colors.black : Colors.white;
    final radius = math.min(size.shortestSide * .18, 6 * scale);
    final pad = math.min(size.shortestSide * .08, 3 * scale);
    final direction = RegExp(r'^[^a-zA-Z\u3040-\u9fff]*[\u0590-\u08ff]')
            .hasMatch(b.translated)
        ? TextDirection.rtl
        : TextDirection.ltr;
    TextStyle style(double font) => TextStyle(
        inherit: false,
        color: foreground,
        fontSize: font,
        height: 1.16,
        fontWeight: FontWeight.w500,
        decoration: TextDecoration.none);
    double lo = .1, hi = settings.fontSize * scale;
    final p =
        TextPainter(textDirection: direction, textAlign: TextAlign.center);
    try {
      for (int i = 0; i < 10; i++) {
        final mid = i == 0 ? hi : (lo + hi) / 2;
        p.text = TextSpan(text: b.translated, style: style(mid));
        p.layout(maxWidth: size.width - 2 * pad);
        if (p.height <= size.height - 2 * pad &&
            p
                .computeLineMetrics()
                .every((line) => line.width <= size.width - 2 * pad + .01)) {
          lo = mid;
          if (i == 0) {
            break;
          }
        } else {
          hi = mid;
        }
      }
    } finally {
      p.dispose();
    }
    return DialogueLayout._(background.withValues(alpha: settings.opacity),
        radius, style(lo), direction, pad);
  }
}

class DialogueOverlay extends StatelessWidget {
  final TranslationBubble bubble;
  final TranslationSettings settings;
  final Size size;
  final bool selected;
  const DialogueOverlay(
      {super.key,
      required this.bubble,
      required this.settings,
      required this.size,
      required this.selected});
  @override
  Widget build(BuildContext context) {
    final layout = DialogueLayout(bubble, size, settings);
    return Container(
        clipBehavior: Clip.antiAlias,
        padding: EdgeInsets.all(layout.padding),
        decoration: BoxDecoration(
            color: layout.mask,
            borderRadius: BorderRadius.circular(layout.radius)),
        foregroundDecoration: selected
            ? BoxDecoration(
                border: Border.all(color: Colors.blue, width: 2),
                borderRadius: BorderRadius.circular(layout.radius))
            : null,
        alignment: Alignment.center,
        child: Text(bubble.translated,
            style: layout.style,
            textAlign: TextAlign.center,
            textDirection: layout.direction,
            textScaler: TextScaler.noScaling));
  }
}

Future<Uint8List> renderTranslatedPage(ui.Image image,
    List<TranslationBubble> bubbles, TranslationSettings settings) async {
  final scale = math.min(1.0, 4096 / math.max(image.width, image.height));
  final w = math.max(1, (image.width * scale).round()),
      h = math.max(1, (image.height * scale).round());
  final size = Size(w.toDouble(), h.toDouble());
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.medium);
  for (final b in bubbles) {
    final r = bubbleRect(b, size);
    if (r.isEmpty) {
      continue;
    }
    final layout = DialogueLayout(b, r.size, settings, scale: size.width / 400);
    final mask = RRect.fromRectAndRadius(r, Radius.circular(layout.radius));
    canvas.save();
    canvas.clipRRect(mask);
    canvas.drawRect(r, Paint()..color = layout.mask);
    final p = TextPainter(
        text: TextSpan(text: b.translated, style: layout.style),
        textAlign: TextAlign.center,
        textDirection: layout.direction);
    try {
      p.layout(maxWidth: r.width - 2 * layout.padding);
      p.paint(canvas, r.center - Offset(p.width / 2, p.height / 2));
    } finally {
      p.dispose();
      canvas.restore();
    }
  }
  final picture = recorder.endRecording();
  ui.Image? out;
  try {
    out = await picture.toImage(w, h);
    final bytes = await out.toByteData(format: ui.ImageByteFormat.png);
    if (bytes == null) {
      throw const TranslationFailure('页面编码失败。');
    }
    return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
  } finally {
    out?.dispose();
    picture.dispose();
  }
}
