import 'layer.dart';

/// Layers and groups are kept in one list from bottom to top. A group is an
/// entry of its own right above everything it contains, and its members name it
/// as their parent. Code that only cares about drawn layers can thus go through
/// the list as if there were no groups.

/// How many groups may be nested in each other.
const int kMaxGroupDepth = 8;

/// Where a dragged layer is put, seen in the panel (topmost layer first).
enum LayerDrop { above, below, into }

abstract final class LayerTree {
  static int indexOf(List<SketchLayer> layers, String id) =>
      layers.indexWhere((l) => l.id == id);

  static SketchLayer? _byId(List<SketchLayer> layers, String? id) {
    if (id == null) return null;
    for (final layer in layers) {
      if (layer.id == id) return layer;
    }
    return null;
  }

  /// The groups that contain [layer], innermost first.
  static Iterable<SketchLayer> ancestors(
    List<SketchLayer> layers,
    SketchLayer layer,
  ) sync* {
    var parent = _byId(layers, layer.parentId);
    // The limit only matters for damaged files.
    for (var i = 0; parent != null && i < layers.length; i++) {
      yield parent;
      parent = _byId(layers, parent.parentId);
    }
  }

  static int depthOf(List<SketchLayer> layers, SketchLayer layer) =>
      ancestors(layers, layer).length;

  static bool isInside(
    List<SketchLayer> layers,
    SketchLayer layer,
    String groupId,
  ) => ancestors(layers, layer).any((group) => group.id == groupId);

  /// Index of the lowest entry that belongs to the entry at [index].
  static int blockStart(List<SketchLayer> layers, int index) {
    final entry = layers[index];
    if (!entry.isGroup) return index;
    var start = index;
    while (start > 0 && isInside(layers, layers[start - 1], entry.id)) {
      start--;
    }
    return start;
  }

  /// The entry at [index] with everything in it; the entry itself comes last.
  static List<SketchLayer> block(List<SketchLayer> layers, int index) =>
      layers.sublist(blockStart(layers, index), index + 1);

  /// Levels of groups in [block], 0 for a layer.
  static int _height(List<SketchLayer> block) {
    var height = 0;
    for (final layer in block) {
      if (!layer.isGroup) continue;
      final depth = depthOf(block, layer) + 1;
      if (depth > height) height = depth;
    }
    return height;
  }

  /// The entry next to [id] below it within the same group.
  static SketchLayer? siblingBelow(List<SketchLayer> layers, String id) {
    final index = indexOf(layers, id);
    if (index < 0) return null;
    final start = blockStart(layers, index);
    if (start == 0) return null;
    final below = layers[start - 1];
    return below.parentId == layers[index].parentId ? below : null;
  }

  static SketchLayer? siblingAbove(List<SketchLayer> layers, String id) {
    final index = indexOf(layers, id);
    if (index < 0) return null;
    for (final layer in layers.skip(index + 1)) {
      if (layer.parentId == layers[index].parentId) return layer;
      if (layer.id == layers[index].parentId) return null;
    }
    return null;
  }

  /// Whether every group fits the depth limit.
  static bool _depthAllowed(List<SketchLayer> layers) =>
      layers.every((l) => !l.isGroup || depthOf(layers, l) < kMaxGroupDepth);

  /// Moves [id] with its contents next to or into [targetId]. Null when that is
  /// impossible or changes nothing.
  static List<SketchLayer>? move(
    List<SketchLayer> layers,
    String id,
    String targetId,
    LayerDrop place,
  ) {
    final index = indexOf(layers, id);
    final target = _byId(layers, targetId);
    if (index < 0 || target == null || id == targetId) return null;
    if (isInside(layers, target, id)) return null;
    if (place == LayerDrop.into && !target.isGroup) return null;

    final start = blockStart(layers, index);
    final moved = layers.sublist(start, index + 1);
    final parentId = place == LayerDrop.into ? targetId : target.parentId;
    if (moved.last.parentId != parentId) {
      moved.last = moved.last.withParent(parentId);
    }
    final rest = [...layers]..removeRange(start, index + 1);
    final at = indexOf(rest, targetId);
    rest.insertAll(switch (place) {
      LayerDrop.above => at + 1,
      LayerDrop.into => at,
      LayerDrop.below => blockStart(rest, at),
    }, moved);

    if (!_depthAllowed(rest)) return null;
    for (var i = 0; i < rest.length; i++) {
      if (!identical(rest[i], layers[i])) return rest;
    }
    return null;
  }

  /// Adds the entries [added] with their contents directly above [anchorId].
  /// An open group as anchor takes them in as its topmost members, unless they
  /// are to be put [beside] it.
  static List<SketchLayer> insertAbove(
    List<SketchLayer> layers,
    String anchorId,
    List<SketchLayer> added, {
    bool beside = false,
  }) {
    final index = indexOf(layers, anchorId);
    if (index < 0) return [...layers, ...added];
    final anchor = layers[index];
    final into = anchor.isGroup && !anchor.collapsed && !beside;
    // Clipped layers above must not lose what they are clipped to.
    final clipped = !into && (siblingAbove(layers, anchorId)?.clipped ?? false);
    final ids = {for (final layer in added) layer.id};
    SketchLayer placed(SketchLayer layer) => layer
        .withParent(into ? anchor.id : anchor.parentId)
        .copyWith(clipped: clipped ? true : null);
    return [...layers]..insertAll(into ? index : index + 1, [
      for (final layer in added)
        ids.contains(layer.parentId) ? layer : placed(layer),
    ]);
  }

  /// The entries at the level of [id] from the one it is clipped to, or
  /// itself, up to the last one that is clipped to the same.
  static List<SketchLayer> clipUnit(List<SketchLayer> layers, String id) {
    var base = _byId(layers, id);
    if (base == null) return const [];
    while (base!.clipped) {
      final below = siblingBelow(layers, base.id);
      if (below == null) break;
      base = below;
    }
    final result = [base];
    for (
      var next = siblingAbove(layers, base.id);
      next != null && next.clipped;
      next = siblingAbove(layers, next.id)
    ) {
      result.add(next);
    }
    return result;
  }

  /// Puts the entries [ids] with their contents into [group], which takes the
  /// place of the topmost one. Null when they are nested too deeply.
  static List<SketchLayer>? group(
    List<SketchLayer> layers,
    Set<String> ids,
    SketchLayer group,
  ) {
    // Members of a chosen group come along with it.
    final roots = [
      for (final layer in layers)
        if (ids.contains(layer.id) &&
            !ancestors(layers, layer).any((g) => ids.contains(g.id)))
          layer,
    ];
    if (roots.isEmpty) return null;
    final top = roots.last;
    final members = <SketchLayer>[
      for (final root in roots)
        ...block(
          layers,
          indexOf(layers, root.id),
        ).map((l) => l.id == root.id ? l.withParent(group.id) : l),
    ];
    final taken = {for (final layer in members) layer.id};
    final result = <SketchLayer>[
      for (final layer in layers)
        if (layer.id == top.id) ...[
          ...members,
          group.withParent(top.parentId),
        ] else if (!taken.contains(layer.id))
          layer,
    ];
    return _depthAllowed(result) ? result : null;
  }

  /// Removes the group [id] but keeps its members in its place.
  static List<SketchLayer>? ungroup(List<SketchLayer> layers, String id) {
    final group = _byId(layers, id);
    if (group == null || !group.isGroup) return null;
    return [
      for (final layer in layers)
        if (layer.id != id)
          layer.parentId == id ? layer.withParent(group.parentId) : layer,
    ];
  }

  /// Whether the group [id] could take in the entry [layerId].
  static bool accepts(List<SketchLayer> layers, String id, String layerId) {
    final group = _byId(layers, id);
    final index = indexOf(layers, layerId);
    if (group == null || !group.isGroup || index < 0 || id == layerId) {
      return false;
    }
    if (layers[index].parentId == id || isInside(layers, group, layerId)) {
      return false;
    }
    return depthOf(layers, group) + 1 + _height(block(layers, index)) <=
        kMaxGroupDepth;
  }

  /// Repairs a list read from a file: unknown parents, loops, members that are
  /// not next to their group and groups nested too deeply.
  static List<SketchLayer> repaired(List<SketchLayer> layers) {
    if (layers.every((l) => !l.isGroup && l.parentId == null)) return layers;
    final groups = {
      for (final layer in layers)
        if (layer.isGroup) layer.id,
    };
    String? parentOf(SketchLayer layer) {
      final parentId = layer.parentId;
      if (parentId == null || !groups.contains(parentId)) return null;
      final above = [...ancestors(layers, layer)];
      final loop =
          above.length >= layers.length || above.any((g) => g.id == layer.id);
      return loop || layer.isGroup && above.length >= kMaxGroupDepth
          ? null
          : parentId;
    }

    final members = <String?, List<SketchLayer>>{};
    for (final layer in layers) {
      final parentId = parentOf(layer);
      (members[parentId] ??= []).add(
        parentId == layer.parentId ? layer : layer.withParent(parentId),
      );
    }
    final result = <SketchLayer>[];
    void add(String? parentId) {
      for (final layer in members[parentId] ?? const <SketchLayer>[]) {
        if (layer.isGroup) add(layer.id);
        result.add(layer);
      }
    }

    add(null);
    return result;
  }
}
