/// A sanctuary floor marker: mobs never target, claw, or enter this rect.
/// Purely visual — the server enforces the actual protection (mob aggro
/// skips players inside, and mob bodies collide with the rect like a wall).
library;

import 'dart:math' as math;
import 'dart:ui';

import 'package:flame/components.dart';
import 'package:flame/text.dart';
import 'package:flutter/painting.dart' show TextStyle, FontWeight, Shadow;

import '../../net/zones.dart';
import '../render/isometric_projection.dart';

class SafeZonePad extends PositionComponent {
  /// [rect] is one [ZoneMap.safeZones] entry: [x, y, w, h] top-left.
  SafeZonePad(List<double> rect)
    : super(
        position: Vector2(rect[0], rect[1]),
        size: Vector2(rect[2], rect[3]),
        // Flat on the floor: above the ground bake, below every actor.
        priority: -500000,
      );

  double _t = 0;

  static const _glow = Color(0xFF3FD98C);

  late final TextPaint _label = TextPaint(
    style: const TextStyle(
      color: Color(0xFFC8F5DD),
      fontSize: 12,
      fontWeight: FontWeight.w800,
      letterSpacing: 1.5,
      shadows: [Shadow(color: Color(0xE0000000), blurRadius: 4)],
    ),
  );

  /// One pad per safe zone of [map].
  static List<SafeZonePad> all(ZoneMap map) => [
    for (final z in map.safeZones) SafeZonePad(z),
  ];

  @override
  void update(double dt) => _t += dt;

  @override
  void render(Canvas canvas) {
    final pulse = 0.55 + 0.25 * math.sin(_t * 1.6);
    final rect = size.toRect();

    // Soft outer glow, then a barely-there tint and a bright rim — calm and
    // steady where the portal pad swirls, so the two floor markers read
    // differently at a glance.
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect.inflate(7), const Radius.circular(16)),
      Paint()
        ..color = _glow.withValues(alpha: 0.16 * pulse)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(12)),
      Paint()..color = _glow.withValues(alpha: 0.07),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(12)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = _glow.withValues(alpha: pulse),
    );

    // Corner ticks frame the boundary so the protected area stays readable
    // even when most of the pad is off-screen.
    final tick = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..color = _glow.withValues(alpha: 0.6 + 0.3 * pulse);
    const len = 18.0;
    final w = size.x, h = size.y;
    for (final (cx, cy, sx, sy) in [
      (0.0, 0.0, 1.0, 1.0),
      (w, 0.0, -1.0, 1.0),
      (0.0, h, 1.0, -1.0),
      (w, h, -1.0, -1.0),
    ]) {
      canvas.drawPath(
        Path()
          ..moveTo(cx + sx * len, cy)
          ..lineTo(cx, cy)
          ..lineTo(cx, cy + sy * len),
        tick,
      );
    }

    canvas.save();
    canvas.translate(size.x / 2, -12);
    IsometricProjection.cancelForUprightDrawing(canvas);
    _label.render(canvas, 'SAFE ZONE', Vector2.zero(), anchor: Anchor.center);
    canvas.restore();
  }
}
