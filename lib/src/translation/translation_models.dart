// SPDX-License-Identifier: GPL-3.0-only
// The normalized bbox contract is shared with bilingual-lite v0.6.0.
import 'dart:convert';
import 'dart:ui';

class TranslationFailure implements Exception {
  final String message;
  final int? status;
  final bool retryable;
  const TranslationFailure(this.message, {this.status, this.retryable = false});
  @override
  String toString() => message;
}

class TranslationBubble {
  final String original;
  final String translated;
  final Rect bounds; // 0..1, relative to the image's painted rectangle.
  final Map<String, String> terms;
  final int? background;
  const TranslationBubble(this.original, this.translated, this.bounds,
      {this.terms = const {}, this.background});

  static TranslationBubble fromResult(
      String source, String target, Rect bounds, dynamic suggestions) {
    // Admit only short names grounded in both sides of this exact pair.
    final terms = <String, String>{};
    if (suggestions is Map) {
      final name = RegExp(r"^[\p{L}\p{M}\p{N}・\- ']{1,28}$", unicode: true);
      for (final e in suggestions.entries.take(6)) {
        if (e.key is! String || e.value is! String) {
          continue;
        }
        final a = (e.key as String).trim(), b = (e.value as String).trim();
        if (a.length >= 2 &&
            b.isNotEmpty &&
            name.hasMatch(a) &&
            name.hasMatch(b) &&
            source.replaceAll('\n', '').contains(a) &&
            target.contains(b)) {
          terms[a] = b;
        }
      }
    }
    return TranslationBubble(source, target, bounds,
        terms: Map.unmodifiable(terms));
  }

  TranslationBubble withBackground(int color) =>
      TranslationBubble(original, translated, bounds,
          terms: terms, background: color);

  TranslationBubble withBounds(Rect value) =>
      TranslationBubble(original, translated, value,
          terms: terms, background: background);

  static List<TranslationBubble> parse(String content) {
    final dynamic decoded = parseJsonContent(content);
    final dynamic list = decoded is Map ? decoded['bubbles'] : decoded;
    if (list is! List || list.length > 60) {
      throw const TranslationFailure('译文格式无效，请重试或框选更小区域。');
    }
    return list.map((dynamic item) {
      if (item is! Map ||
          item['bbox'] is! List ||
          (item['bbox'] as List).length != 4) {
        throw const TranslationFailure('译文缺少有效坐标，请尝试框选翻译。');
      }
      final box = item['bbox'] as List;
      if (box.any((v) => v is! num || !v.isFinite || v < 0 || v > 1000) ||
          box[2] <= box[0] ||
          box[3] <= box[1]) {
        throw const TranslationFailure('译文坐标超出图片范围，请尝试框选翻译。');
      }
      return TranslationBubble.fromResult(
        validText(item['original'], allowEmpty: true),
        validText(item['translated']),
        Rect.fromLTRB(
            box[1] / 1000, box[0] / 1000, box[3] / 1000, box[2] / 1000),
        item['terms'],
      );
    }).toList(growable: false);
  }
}

dynamic parseJsonContent(String content) {
  var text = content.trim();
  if (text.startsWith('```')) {
    text = text
        .replaceFirst(RegExp(r'^```(?:json)?\s*'), '')
        .replaceFirst(RegExp(r'\s*```$'), '');
  }
  try {
    return jsonDecode(text);
  } catch (_) {
    throw const TranslationFailure('译文格式无效，请重试或减少本次内容。', retryable: true);
  }
}

String validText(dynamic value, {bool allowEmpty = false}) {
  if (value is! String ||
      (!allowEmpty && value.trim().isEmpty) ||
      value.length > 6000) {
    throw const TranslationFailure('模型未返回有效译文，请重试。', retryable: true);
  }
  return value.trim();
}

Rect clampTranslationRect(Rect rect) {
  final w = rect.width.clamp(0.035, 1.0);
  final h = rect.height.clamp(0.025, 1.0);
  return Rect.fromLTWH(
      rect.left.clamp(0, 1 - w), rect.top.clamp(0, 1 - h), w, h);
}
