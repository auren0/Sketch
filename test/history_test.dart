import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/history.dart';

void main() {
  group('HistoryManager', () {
    test('undoes and redoes snapshots in order', () {
      final history = HistoryManager<String>();
      history.record('a', 'first');
      history.record('b', 'second');

      final previous = history.undo('c');
      expect(previous, 'b');
      expect(history.canRedo, isTrue);

      final next = history.redo('b');
      expect(next, 'c');
    });

    test('clears redo when a new edit is recorded', () {
      final history = HistoryManager<String>();
      history.record('a', 'first');
      expect(history.undo('b'), 'a');
      expect(history.canRedo, isTrue);

      history.record('a', 'new branch');
      expect(history.canRedo, isFalse);
    });

    test('groups continuous changes into one entry', () {
      final history = HistoryManager<String>();
      history.beginGroup('a', 'opacity');
      history.endGroup('b');

      expect(history.undoCount, 1);
      expect(history.undo('b'), 'a');
    });

    test('ignores an empty group', () {
      final history = HistoryManager<String>();
      history.beginGroup('a', 'opacity');
      history.endGroup('a');
      expect(history.undoCount, 0);
    });

    test('respects the snapshot limit', () {
      final history = HistoryManager<int>(limit: 3);
      for (var index = 0; index < 10; index++) {
        history.record(index, 'edit');
      }
      expect(history.undoCount, 3);
    });

    test('clear removes both stacks', () {
      final history = HistoryManager<String>();
      history.record('a', 'first');
      history.undo('b');
      history.clear();
      expect(history.canUndo, isFalse);
      expect(history.canRedo, isFalse);
    });
  });
}
