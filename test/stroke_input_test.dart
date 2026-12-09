import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/stroke_input.dart';
import 'package:sketch/src/models/brush.dart';

void main() {
  group('StrokeSampler', () {
    test('begins with one point and interpolates fast movement', () {
      final sampler = StrokeSampler(smoothing: 0, spacing: 0.5, size: 4)
        ..begin(const Offset(10, 10), 1, 0);

      sampler.add(const Offset(30, 10), 1, 0);

      expect(sampler.points.length, greaterThan(10));
      expect(sampler.points.first.position, const Offset(10, 10));
      expect(sampler.points.last.position.dx, closeTo(30, 0.001));
      expect(sampler.points.last.position.dy, closeTo(10, 0.001));
    });

    test('interpolates pressure between samples', () {
      final sampler = StrokeSampler(smoothing: 0, spacing: 0.5, size: 2)
        ..begin(Offset.zero, 0.1, 0);
      sampler.add(const Offset(12, 0), 0.9, 0);

      final middle = sampler.points[sampler.points.length ~/ 2];
      expect(middle.pressure, greaterThan(0.1));
      expect(middle.pressure, lessThan(0.9));
    });

    test('finish appends the exact pointer-up position', () {
      final sampler = StrokeSampler(smoothing: 0.8, spacing: 0.2, size: 8)
        ..begin(Offset.zero, 1, 0);
      sampler.add(const Offset(100, 100), 1, 0);
      sampler.finish(const Offset(110, 108), 1, 0);

      expect(sampler.points.last.position, const Offset(110, 108));
    });

    test('ignores duplicate samples', () {
      final sampler = StrokeSampler(smoothing: 0, spacing: 0.1, size: 4)
        ..begin(const Offset(5, 5), 1, 0);
      final before = sampler.points.length;
      sampler.add(const Offset(5, 5), 1, 0);
      expect(sampler.points.length, before);
    });

    test('respects the point budget', () {
      final sampler = StrokeSampler(
        smoothing: 0,
        spacing: 0.05,
        size: 1,
        maxPoints: 50,
      )..begin(Offset.zero, 1, 0);
      sampler.add(const Offset(5000, 0), 1, 0);
      expect(sampler.points.length, lessThanOrEqualTo(50));
    });

    test('zero stabilization passes raw positions through with zero latency', () {
      final sampler = StrokeSampler(smoothing: 0, spacing: 0.5, size: 4)
        ..begin(const Offset(0, 0), 1, 0);
      sampler.add(const Offset(10, 5), 1, 0);
      expect(sampler.points.last.position, equals(const Offset(10, 5)));

      sampler.add(const Offset(25, -4), 1, 0);
      expect(sampler.points.last.position, equals(const Offset(25, -4)));
    });

    test('non-zero stabilization smooths jitter and catches up smoothly on finish', () {
      final sampler = StrokeSampler(smoothing: 0.85, spacing: 0.25, size: 8)
        ..begin(const Offset(0, 0), 0.3, 0);

      sampler.add(const Offset(40, 20), 0.8, 0);
      // Stabilized point lags behind raw pointer (40, 20) while moving.
      expect(sampler.points.last.position.dx, lessThan(40));
      expect(sampler.points.last.position.dy, lessThan(20));

      final beforeFinishCount = sampler.points.length;
      sampler.finish(const Offset(42, 22), 0.9, 0);
      // Smooth tail catch-up emits intermediate points and ends at exact pointer-up.
      expect(sampler.points.length, greaterThan(beforeFinishCount + 1));
      expect(sampler.points.last.position, equals(const Offset(42, 22)));
      expect(sampler.points.last.pressure, closeTo(0.9, 0.001));
    });

    test('all built-in tool defaults start at 0% stabilization', () {
      for (final tool in EditorTool.values) {
        expect(BrushSpec.defaults(tool).smoothing, equals(0));
      }
    });
  });
}
