/// SparkSpatterFX — kinetic impact debris. On contact, tiny particles are
/// thrown back along the inverse of the bullet's travel direction, arc under
/// gravity (each particle carries its own altitude in the 2.5D plane), skip
/// off the floor and burn out. Sparks for world hits; a redder, heavier
/// spray for flesh. Removes itself once the last particle dies.
library;

import 'dart:math' as math;
import 'dart:ui';

import 'package:flame/components.dart';

import '../palette.dart';
import '../render/isometric_projection.dart';

class _Debris {
  _Debris(this.vel, this.z, this.vz, this.life, this.size) : life0 = life;
  final Vector2 pos = Vector2.zero(); // ground-plane offset from the impact
  final Vector2 vel; // ground-plane velocity
  double z; // altitude above the floor
  double vz; // vertical velocity
  double life;
  final double life0;
  final double size;
}

class SparkSpatterFX extends PositionComponent {
  SparkSpatterFX(
    Vector2 pos, {
    required this.impactAngle,
    this.blood = false,
    int seed = 0,
  }) : super(position: pos.clone(), priority: 2000000001) {
    final rng = math.Random(
      seed ^ (pos.x.toInt() * 73856093) ^ (pos.y.toInt() * 19349663),
    );
    final back = impactAngle + math.pi; // debris kicks straight back out
    final count = blood ? 18 : 12;
    for (var i = 0; i < count; i++) {
      final a = back + (rng.nextDouble() * 2 - 1) * _spreadHalf;
      final speed = 70 + rng.nextDouble() * (blood ? 240 : 340);
      _debris.add(
        _Debris(
          Vector2(math.cos(a), math.sin(a))..scale(speed),
          _impactHeight,
          30 + rng.nextDouble() * 150, // popped upward, gravity takes over
          0.3 + rng.nextDouble() * 0.35,
          blood ? 1.6 + rng.nextDouble() * 2.2 : 1.0 + rng.nextDouble() * 1.6,
        ),
      );
    }
  }

  /// Direction (radians) the bullet was travelling when it made contact.
  final double impactAngle;

  /// Body hit: redder, heavier spray that sticks instead of skipping.
  final bool blood;

  static const double _spreadHalf = 0.55; // cone around the inverse vector
  static const double _impactHeight = 9; // bullets fly at torso height
  static const double _gravity = 760; // px/s^2
  static const double _ringLife = 0.2;

  final List<_Debris> _debris = [];
  double _ring = 0;

  @override
  void update(double dt) {
    _ring += dt;
    for (final p in _debris) {
      p.life -= dt;
      p.pos.add(p.vel * dt);
      p.vel.scale(math.max(0, 1 - (blood ? 4.5 : 2.5) * dt));
      p.vz -= _gravity * dt;
      p.z += p.vz * dt;
      if (p.z <= 0) {
        // Floor contact: sparks skip, blood mostly sticks.
        p.z = 0;
        p.vz = -p.vz * (blood ? 0.1 : 0.4);
        p.vel.scale(blood ? 0.3 : 0.6);
      }
    }
    _debris.removeWhere((p) => p.life <= 0);
    if (_debris.isEmpty && _ring >= _ringLife) removeFromParent();
  }

  @override
  void render(Canvas canvas) {
    // Impact shock ring for the first frames.
    if (_ring < _ringLife) {
      final k = _ring / _ringLife;
      canvas.drawCircle(
        Offset.zero,
        4 + k * 24,
        Paint()
          ..color = (blood ? Palette.blood : Palette.spark).withValues(
            alpha: (1 - k) * 0.55,
          )
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5 * (1 - k) + 0.5,
      );
    }

    for (final p in _debris) {
      final f = (p.life / p.life0).clamp(0.0, 1.0);
      final Color color;
      if (blood) {
        color = Color.lerp(const Color(0xFF8E1F2A), Palette.blood, f)!;
      } else {
        color = f > 0.55
            ? Color.lerp(Palette.spark, Palette.muzzleCore, (f - 0.55) / 0.45)!
            : Color.lerp(Palette.muzzleEmber, Palette.spark, f / 0.55)!;
      }
      // Altitude is a screen-vertical dimension, so convert it back through
      // the projection before the world matrix is applied.
      final lift = p.z / (2 * IsometricProjection.vertical);
      final at = Offset(p.pos.x - lift, p.pos.y - lift);
      final liftVelocity = p.vz / (2 * IsometricProjection.vertical);
      final tail =
          Offset(p.vel.x - liftVelocity, p.vel.y - liftVelocity) * 0.02;
      canvas.drawLine(
        at,
        at - tail,
        Paint()
          ..color = color.withValues(alpha: f)
          ..strokeWidth = p.size * (0.5 + 0.5 * f)
          ..strokeCap = StrokeCap.round,
      );
    }
  }
}
