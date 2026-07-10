/// BulletTracerFX — a vibrant neon streak drawn from the gun barrel to the
/// exact terminal point of the shot (server-reported impact, or max range on
/// a miss). The glow halo comes from re-drawing the streak inside a layer
/// blurred with [ImageFilter.blur]; the whole line fades out linearly and the
/// component removes itself when its lifespan completes.
///
/// Purely cosmetic — hit resolution stays authoritative on the server.
library;

import 'dart:math' as math;
import 'dart:ui';

import 'package:flame/components.dart';

import '../palette.dart';

class BulletTracerFX extends PositionComponent {
  BulletTracerFX({
    required Vector2 start,
    required Vector2 end,
    Color? color,
    this.life = 0.16,
  }) : _delta = end - start,
       _color = color ?? Palette.tracer,
       super(position: start.clone(), priority: 1900000000);

  /// Convenience for the common case: a shot from [origin] along [angle]
  /// that terminated after [distance] px.
  BulletTracerFX.ray({
    required Vector2 origin,
    required double angle,
    required double distance,
    Color? color,
    double life = 0.16,
  }) : this(
         start: origin,
         end: origin + Vector2(math.cos(angle), math.sin(angle)) * distance,
         color: color,
         life: life,
       );

  final Vector2 _delta;
  final Color _color;

  /// Total lifespan in seconds; alpha runs 1 -> 0 linearly across it.
  final double life;

  double _t = 0;

  @override
  void update(double dt) {
    _t += dt;
    if (_t >= life) removeFromParent();
  }

  @override
  void render(Canvas canvas) {
    final k = (1 - _t / life).clamp(0.0, 1.0); // linear fade
    if (k <= 0) return;
    final end = Offset(_delta.x, _delta.y);

    // Neon halo: the streak drawn inside a layer that is blurred as a whole
    // by ImageFilter.blur, then composited back over the scene.
    canvas.saveLayer(
      Rect.fromPoints(Offset.zero, end).inflate(24),
      Paint()..imageFilter = ImageFilter.blur(sigmaX: 6, sigmaY: 6),
    );
    canvas.drawLine(
      Offset.zero,
      end,
      Paint()
        ..color = _color.withValues(alpha: 0.85 * k)
        ..strokeWidth = 6
        ..strokeCap = StrokeCap.round,
    );
    canvas.restore();

    // Saturated body + white-hot core on top of the halo.
    canvas.drawLine(
      Offset.zero,
      end,
      Paint()
        ..color = _color.withValues(alpha: 0.9 * k)
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawLine(
      Offset.zero,
      end,
      Paint()
        ..color = Palette.muzzleCore.withValues(alpha: k)
        ..strokeWidth = 1.1
        ..strokeCap = StrokeCap.round,
    );
  }
}
