/// Shared 2:1 dimetric (game-isometric) projection.
///
/// Gameplay stays in the server's rectangular XY plane. Rendering projects
/// that plane to a diamond and pointer input applies the exact inverse.
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flame/components.dart';

abstract final class IsometricProjection {
  /// An 80x80 logical tile becomes a 120x60 screen-space diamond.
  static const double horizontal = 0.75;
  static const double vertical = 0.375;

  static Vector2 project(Vector2 world, {Vector2? out}) {
    final x = (world.x - world.y) * horizontal;
    final y = (world.x + world.y) * vertical;
    return (out?..setValues(x, y)) ?? Vector2(x, y);
  }

  static Vector2 point(double x, double y) =>
      Vector2((x - y) * horizontal, (x + y) * vertical);

  static Vector2 unproject(Vector2 screen, {Vector2? out}) {
    final x = screen.x / (2 * horizontal) + screen.y / (2 * vertical);
    final y = -screen.x / (2 * horizontal) + screen.y / (2 * vertical);
    return (out?..setValues(x, y)) ?? Vector2(x, y);
  }

  /// Convert a logical ground-plane direction to its visible screen angle.
  static double screenAngle(double worldAngle) {
    final dx = math.cos(worldAngle), dy = math.sin(worldAngle);
    return math.atan2((dx + dy) * vertical, (dx - dy) * horizontal);
  }

  /// Sort key for feet/contact points in the projected view.
  static int depth(double x, double y) => ((x + y) * 100).round();

  /// Move a ground point vertically upward by [pixels] after projection.
  static Vector2 lift(Vector2 point, double pixels) {
    final logical = pixels / (2 * vertical);
    return Vector2(point.x - logical, point.y - logical);
  }

  /// Projection applied once around the complete world render.
  static final Float64List matrix = Float64List.fromList([
    horizontal,
    vertical,
    0,
    0,
    -horizontal,
    vertical,
    0,
    0,
    0,
    0,
    1,
    0,
    0,
    0,
    0,
    1,
  ]);

  /// Cancels the world's projection at an actor's contact point, keeping
  /// character sprites, names, and health bars upright on the screen.
  static final Float64List inverseMatrix = Float64List.fromList([
    1 / (2 * horizontal),
    -1 / (2 * horizontal),
    0,
    0,
    1 / (2 * vertical),
    1 / (2 * vertical),
    0,
    0,
    0,
    0,
    1,
    0,
    0,
    0,
    0,
    1,
  ]);

  static void cancelForUprightDrawing(Canvas canvas) =>
      canvas.transform(inverseMatrix);
}

class IsometricWorld extends World {
  @override
  void renderFromCamera(Canvas canvas) {
    canvas.save();
    canvas.transform(IsometricProjection.matrix);
    super.renderFromCamera(canvas);
    canvas.restore();
  }
}
