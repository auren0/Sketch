import 'package:flutter/foundation.dart';

@immutable
class HistoryEntry<T> {
  const HistoryEntry(this.state, this.label);

  final T state;
  final String label;
}

/// Bounded snapshot history for an immutable document.
///
/// Snapshots share their stroke containers with the live document, so storing
/// 60 undo states does not duplicate stroke point data. Destructive operations
/// (delete layer, clear canvas) are the only ones that keep otherwise-unused
/// stroke containers alive, which is exactly what makes undo possible.
class HistoryManager<T> {
  HistoryManager({this.limit = 60}) : assert(limit > 0);

  final int limit;
  final List<HistoryEntry<T>> _undo = [];
  final List<HistoryEntry<T>> _redo = [];

  T? _groupStart;
  String? _groupLabel;

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  int get undoCount => _undo.length;
  int get redoCount => _redo.length;

  String? get nextUndoLabel => _undo.isEmpty ? null : _undo.last.label;
  String? get nextRedoLabel => _redo.isEmpty ? null : _redo.last.label;

  bool get isGrouping => _groupStart != null;

  void record(T previous, String label) {
    // A group is committed atomically; nested recordings are ignored.
    if (isGrouping) return;
    _undo.add(HistoryEntry(previous, label));
    if (_undo.length > limit) {
      _undo.removeRange(0, _undo.length - limit);
    }
    _redo.clear();
  }

  /// Starts grouping continuous changes (for example a layer opacity slider).
  /// No history entry is written until [endGroup].
  void beginGroup(T state, String label) {
    if (isGrouping) return;
    _groupStart = state;
    _groupLabel = label;
  }

  /// Commits the group if the state actually changed.
  void endGroup(T current) {
    final start = _groupStart;
    final label = _groupLabel;
    _groupStart = null;
    _groupLabel = null;
    if (start == null || label == null) return;
    if (identical(start, current)) return;
    _undo.add(HistoryEntry(start, label));
    if (_undo.length > limit) {
      _undo.removeRange(0, _undo.length - limit);
    }
    _redo.clear();
  }

  void cancelGroup() {
    _groupStart = null;
    _groupLabel = null;
  }

  /// Returns the previous state and stores [current] for redo.
  T? undo(T current) {
    if (_undo.isEmpty) return null;
    final entry = _undo.removeLast();
    _redo.add(HistoryEntry(current, entry.label));
    if (_redo.length > limit) {
      _redo.removeRange(0, _redo.length - limit);
    }
    return entry.state;
  }

  /// Returns the next state and stores [current] for undo.
  T? redo(T current) {
    if (_redo.isEmpty) return null;
    final entry = _redo.removeLast();
    _undo.add(HistoryEntry(current, entry.label));
    if (_undo.length > limit) {
      _undo.removeRange(0, _undo.length - limit);
    }
    return entry.state;
  }

  /// Forgets everything older than the [count] most recent [label] entries.
  /// For operations whose snapshots do not share data with their neighbours.
  void keepRecent(String label, int count) {
    var found = 0;
    for (var i = _undo.length - 1; i >= 0; i--) {
      if (_undo[i].label == label && ++found == count) {
        _undo.removeRange(0, i);
        return;
      }
    }
  }

  void clear() {
    _undo.clear();
    _redo.clear();
    cancelGroup();
  }
}
