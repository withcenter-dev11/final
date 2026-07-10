import 'dart:math' as math;

import 'package:flame/components.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gun_arena/game/render/isometric_projection.dart';

void main() {
  test('isometric projection is a reversible 2:1 diamond transform', () {
    for (final point in [
      Vector2.zero(),
      Vector2(80, 0),
      Vector2(0, 80),
      Vector2(1234.5, 678.25),
    ]) {
      final roundTrip = IsometricProjection.unproject(
        IsometricProjection.project(point),
      );
      expect(roundTrip.x, closeTo(point.x, 1e-9));
      expect(roundTrip.y, closeTo(point.y, 1e-9));
    }

    final east = IsometricProjection.point(80, 0);
    final south = IsometricProjection.point(0, 80);
    expect(east.x - south.x, closeTo(120, 1e-9));
    expect(east.y + south.y, closeTo(60, 1e-9));
  });

  test('screen angles follow projected ground directions', () {
    expect(
      IsometricProjection.screenAngle(0),
      closeTo(math.atan2(0.375, 0.75), 1e-9),
    );
    expect(
      IsometricProjection.screenAngle(math.pi / 2),
      closeTo(math.atan2(0.375, -0.75), 1e-9),
    );
  });

  test('depth increases toward the projected foreground', () {
    expect(
      IsometricProjection.depth(200, 300),
      greaterThan(IsometricProjection.depth(100, 200)),
    );
  });
}
