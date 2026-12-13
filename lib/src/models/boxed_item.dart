import 'dart:math' as math;
import 'dart:ui';

import 'brush.dart';
import 'stroke.dart';

/// A layer item that is a transformed box and not brush points: an image or a
/// text. It extends [Stroke] so layers, undo, caches and merging treat all
/// alike. The box is scaled (negative = mirrored) and rotated about [center].
abstract class BoxedItem extends Stroke {
  const BoxedItem({
    required super.id,
    super.color = const Color(0x00000000),
    super.atop,
    this.scaleX = 1,
    this.scaleY = 1,
    this.rotation = 0,
  }) : super(
         tool: EditorTool.pixel,
         size: 1,
         opacity: 1,
         hardness: 1,
         smoothing: 0,
         spacing: 1,
         pressureEnabled: false,
         tiltEnabled: false,
         seed: 1,
         points: const [],
       );

  final double scaleX;
  final double scaleY;
  final double rotation;

  /// Size before [scaleX], [scaleY] and [rotation].
  Size get boxSize;

  Offset get center;

  /// How far painting may reach outside the box, before scaling.
  double get inkMargin => 0;

  /// The same item in another place.
  BoxedItem placed({
    required Offset center,
    required double scaleX,
    required double scaleY,
    required double rotation,
  });

  @override
  Rect get bounds {
    final size = boxSize;
    final w = (size.width + inkMargin * 2) * scaleX.abs();
    final h = (size.height + inkMargin * 2) * scaleY.abs();
    final cos = math.cos(rotation).abs();
    final sin = math.sin(rotation).abs();
    return Rect.fromCenter(
      center: center,
      width: w * cos + h * sin,
      height: w * sin + h * cos,
    );
  }
}
