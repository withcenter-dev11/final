/// A walk-on zone teleporter, drawn as a glowing floor pad with its
/// destination name. Purely visual — the server detects the actual transfer
/// when a player stands inside the pad's rect.
library;

import 'dart:math' as math;
import 'dart:ui';

import 'package:flame/components.dart';
import 'package:flame/text.dart';
import 'package:flutter/painting.dart' show TextStyle, FontWeight, Shadow;

import '../../net/zones.dart';
import '../render/isometric_projection.dart';

class PortalPad extends PositionComponent {
  PortalPad(this.portal)
    : super(
        position: Vector2(portal.x, portal.y),
        size: Vector2(portal.w, portal.h),
        // Flat on the floor: above the ground bake, below every actor.
        priority: -500000,
      );

  final Portal portal;

  double _t = 0;

  static const _glow = Color(0xFF7C6FFF);

  late final TextPaint _label = TextPaint(
    style: const TextStyle(
      color: Color(0xFFD9D4FF),
      fontSize: 12,
      fontWeight: FontWeight.w800,
      letterSpacing: 1.5,
      shadows: [Shadow(color: Color(0xE0000000), blurRadius: 4)],
    ),
  );

  @override
  void update(double dt) => _t += dt;

  @override
  void render(Canvas canvas) {
    final pulse = 0.55 + 0.25 * math.sin(_t * 3);
    final rect = size.toRect();

    // Soft outer glow, then the pad body and a bright rim.
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect.inflate(7), const Radius.circular(14)),
      Paint()
        ..color = _glow.withValues(alpha: 0.20 * pulse)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(10)),
      Paint()..color = const Color(0xFF1A1735).withValues(alpha: 0.9),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(10)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = _glow.withValues(alpha: pulse),
    );

    // Swirl rings drifting toward the centre sell the "step in" affordance.
    final c = Offset(size.x / 2, size.y / 2);
    final maxR = math.min(size.x, size.y) * 0.42;
    for (var i = 0; i < 3; i++) {
      final f = 1 - ((_t * 0.5 + i / 3) % 1.0);
      canvas.drawCircle(
        c,
        maxR * f,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = _glow.withValues(alpha: 0.5 * f * pulse),
      );
    }

    canvas.save();
    canvas.translate(size.x / 2, -12);
    IsometricProjection.cancelForUprightDrawing(canvas);
    _label.render(canvas, portal.label, Vector2.zero(), anchor: Anchor.center);
    canvas.restore();
  }
}
