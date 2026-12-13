// SPDX-License-Identifier: GPL-3.0-only
import 'dart:math' as math;
import 'dart:ui';
import 'translation_models.dart';

double _area(Rect r) => r.width * r.height;

/// Work with the original normalized boxes, not the growing union. This
/// prevents empty corners of a joined box from drawing in unrelated text.
bool _sameDialogue(Rect a, Rect b) {
  if (a.isEmpty || b.isEmpty) {
    return false;
  }
  final common = a.intersect(b);
  final w = math.min(a.width, b.width);
  final h = math.min(a.height, b.height);
  final x = common.width / w;
  final y = common.height / h;
  if (x > 0 && y > 0) {
    final cover = _area(common) / math.min(_area(a), _area(b));
    // Favour containment and substantial overlap along a shared column/row.
    // A grazing corner, or a thin cross through another panel, isn't enough.
    if (cover >= .38 || (cover >= .13 && (x >= .67 || y >= .67))) {
      return true;
    }
  }
  // Without actual overlap, require close alignment and a very small gap.
  // Both limits are dimensionless, so zoom and export resolution don't matter.
  bool aligned(double projection, double gap, double span, double crossRatio) =>
      projection >= .85 &&
      crossRatio >= .62 &&
      gap <= math.min(.005, span * .07);
  return aligned(x, -common.height, h, w / math.max(a.width, b.width)) ||
      aligned(y, -common.width, w, h / math.max(a.height, b.height));
}

/// A reversible presentation pass shared by cached, local and vision results.
/// Never change the pieces used for editing, context, or a subsequent request.
List<TranslationBubble> groupDialogue(List<TranslationBubble> pieces) {
  if (pieces.length < 2) {
    return pieces;
  }
  final groups = <List<int>>[];
  for (int i = 0; i < pieces.length; i++) {
    final joined = <int>[i];
    for (int j = groups.length - 1; j >= 0; j--) {
      final group = groups[j];
      if (!group
          .any((k) => _sameDialogue(pieces[k].bounds, pieces[i].bounds))) {
        continue;
      }
      // Limit chain merges across panels. A compact column is allowed to
      // extend along its reading axis but not zigzag across the page.
      final candidate = [...joined, ...group];
      if (candidate.length > 2) {
        final rects = candidate.map((k) => pieces[k].bounds);
        final box = rects.reduce((a, b) => a.expandToInclude(b));
        final maxWidth = rects.map((r) => r.width).reduce(math.max);
        final maxHeight = rects.map((r) => r.height).reduce(math.max);
        if (box.width > maxWidth * 1.65 && box.height > maxHeight * 1.65) {
          continue;
        }
      }
      joined.addAll(groups.removeAt(j));
    }
    groups.add(joined..sort());
  }
  groups.sort((a, b) => a.first.compareTo(b.first));
  return groups.map((indices) {
    if (indices.length == 1) {
      return pieces[indices.first];
    }
    final members = indices.map((i) => pieces[i]);
    final frame =
        members.map((b) => b.bounds).reduce((a, b) => a.expandToInclude(b));
    final largest =
        members.reduce((a, b) => _area(a.bounds) >= _area(b.bounds) ? a : b);
    final kept = <TranslationBubble>[];
    for (final part in members) {
      // Suppress only identical retranslations of the same marked area.
      // Repeated words in different parts of a conversation remain intact.
      final duplicate = kept.any((other) {
        final intersection = other.bounds.intersect(part.bounds);
        return !intersection.isEmpty &&
            _area(intersection) >=
                .75 * math.min(_area(other.bounds), _area(part.bounds)) &&
            part.translated.trim() == other.translated.trim() &&
            part.original.trim() == other.original.trim();
      });
      if (!duplicate) {
        kept.add(part);
      }
    }
    return TranslationBubble(kept.map((b) => b.original).join('\n'),
        kept.map((b) => b.translated.trim()).join('\n'), frame,
        background: largest.background,
        terms: {for (final b in kept) ...b.terms});
  }).toList(growable: false);
}
