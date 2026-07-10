/// MuzzleFlashFX — an instantaneous cone-spread burst of orange particles at
/// the gun tip. The whole effect lives for well under 100 ms and removes
/// itself once its lifespan completes.
library;

import 'dart:math' as math;
import 'dart:ui';

import 'package:flame/components.dart';

import '../palette.dart';

class _FlashParticle {
  _FlashParticle(this.vel, this.life, this.size) : life0 = life;
  final Vector2 pos = Vector2.zero();
  final Vector2 vel;
  double life;
  final double life0;
  final double size;
}

/// Spawn at [PlayerComponent.muzzleWorld] with the shooter's aim angle the
/// instant a shot goes off. All particles are emitted in a single burst in
/// the constructor — there is no ongoing emission.
class MuzzleFlashFX extends PositionComponent {
  MuzzleFlashFX(
    Vector2 pos,
    this.dirAngle, {
    int seed = 0,
    int particleCount = 14,
    double coneHalfAngle = 0.42,
  }) : super(position: pos.clone(), priority: 2000000000) {
    final rng = math.Random(
      seed ^ (pos.x.toInt() * 73856093) ^ (pos.y.toInt() * 19349663),
    );
    for (var i = 0; i < particleCount; i++) {
      final a = dirAngle + (rng.nextDouble() * 2 - 1) * coneHalfAngle;
      final speed = 260 + rng.nextDouble() * 560;
      _particles.add(
        _FlashParticle(
          Vector2(math.cos(a), math.sin(a))..scale(speed),
          0.04 + rng.nextDouble() * (_life - 0.045), // always inside _life
          1.2 + rng.nextDouble() * 1.8,
        ),
      );
    }
  }

  /// Aim direction in radians; the particle cone is centred on it.
  final double dirAngle;

  final List<_FlashParticle> _particles = [];
  double _t = 0;

  /// Hard cap on the whole effect — strictly under 100 ms.
  static const double _life = 0.09;

  @override
  void update(double dt) {
    _t += dt;
    if (_t >= _life) {
      removeFromParent();
      return;
    }
    for (final p in _particles) {
      p.life -= dt;
      p.pos.add(p.vel * dt);
      p.vel.scale(math.max(0, 1 - 9 * dt)); // hard drag: spit fast, die close
    }
    _particles.removeWhere((p) => p.life <= 0);
  }

  @override
  void render(Canvas canvas) {
    final k = (1 - _t / _life).clamp(0.0, 1.0);
    if (k <= 0) return;
    final c = math.cos(dirAngle), s = math.sin(dirAngle);

    // Soft orange glow hugging the barrel tip, with a white-hot core.
    canvas.drawCircle(
      Offset(c * 4, s * 4),
      10 * k + 3,
      Paint()
        ..color = Palette.muzzleOrange.withValues(alpha: 0.5 * k)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, 6 * k + 2),
    );
    canvas.drawCircle(
      Offset(c * 3, s * 3),
      4 * k + 1.5,
      Paint()..color = Palette.muzzleCore.withValues(alpha: k),
    );

    // The cone of burning particles: white-hot young, deep orange dying.
    for (final p in _particles) {
      final f = (p.life / p.life0).clamp(0.0, 1.0); // 1 young -> 0 old
      final color = f > 0.6
          ? Color.lerp(
              Palette.muzzleOrange,
              Palette.muzzleCore,
              (f - 0.6) / 0.4,
            )!
          : Color.lerp(Palette.muzzleEmber, Palette.muzzleOrange, f / 0.6)!;
      final tail = p.vel * 0.016; // short streak along the velocity
      canvas.drawLine(
        Offset(p.pos.x, p.pos.y),
        Offset(p.pos.x - tail.x, p.pos.y - tail.y),
        Paint()
          ..color = color.withValues(alpha: f)
          ..strokeWidth = p.size * f + 0.4
          ..strokeCap = StrokeCap.round,
      );
    }
  }
}
