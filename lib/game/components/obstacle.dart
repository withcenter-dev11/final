/// A cover wall rendered as a raised 2.5D block.
///
/// It extrudes the flat footprint "upward" on screen and depth-sorts against
/// the players by its front (bottom) edge, so a player standing in front of a
/// wall draws over it while one standing behind is occluded — the core of the
/// 2.5D illusion.
library;

import 'dart:ui';

import 'package:flame/components.dart';

import '../../net/zones.dart';
import '../palette.dart';
import '../render/isometric_projection.dart';

class Obstacle extends PositionComponent {
  Obstacle(double x, double y, double w, double h)
    : super(
        position: Vector2(x, y),
        size: Vector2(w, h),
        // Depth key = nearest (east/south) corner of the footprint.
        priority: IsometricProjection.depth(x + w, y + h),
      );

  static const double wallHeight = 52;

  final Paint _top = Paint()..color = Palette.wallTop;
  final Paint _front = Paint()..color = Palette.wallFront;
  final Paint _side = Paint()
    ..color = Color.lerp(Palette.wallFront, Palette.wallTop, 0.28)!;
  final Paint _edge = Paint()
    ..color = Palette.wallEdge
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2;
  final Paint _shadow = Paint()
    ..color = Palette.shadow
    ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10);

  @override
  void render(Canvas canvas) {
    final w = size.x, d = size.y;
    const hgt = wallHeight;

    // In projected space (-h, -h) maps to a straight vertical screen lift.
    // Both south and east faces are visible from the north-west camera.
    final south = Path()
      ..moveTo(0, d)
      ..lineTo(w, d)
      ..lineTo(w - hgt, d - hgt)
      ..lineTo(-hgt, d - hgt)
      ..close();
    final east = Path()
      ..moveTo(w, 0)
      ..lineTo(w, d)
      ..lineTo(w - hgt, d - hgt)
      ..lineTo(w - hgt, -hgt)
      ..close();
    final roof = Path()
      ..moveTo(-hgt, -hgt)
      ..lineTo(w - hgt, -hgt)
      ..lineTo(w - hgt, d - hgt)
      ..lineTo(-hgt, d - hgt)
      ..close();

    final footprint = Path()
      ..moveTo(0, 0)
      ..lineTo(w, 0)
      ..lineTo(w, d)
      ..lineTo(0, d)
      ..close();

    canvas.drawPath(footprint, _shadow);
    canvas.drawPath(south, _front);
    canvas.drawPath(east, _side);
    canvas.drawPath(roof, _top);
    canvas.drawPath(south, _edge);
    canvas.drawPath(east, _edge);
    canvas.drawPath(roof, _edge);
  }

  /// Build every obstacle for [map] (default: the classic arena).
  static List<Obstacle> all([ZoneMap? map]) => [
    for (final o in (map ?? ZoneMap.arena).obstacles)
      Obstacle(o[0], o[1], o[2], o[3]),
  ];
}
