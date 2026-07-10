/// A damage number that pops in at the impact coordinate, drifts upward, and
/// smoothly dissolves its opacity to zero before removing itself.
library;

import 'package:flame/components.dart';
import 'package:flame/text.dart';
import 'package:flutter/painting.dart';

import '../palette.dart';
import '../render/isometric_projection.dart';

class FloatingDamageText extends PositionComponent {
  FloatingDamageText(
    this.text,
    Vector2 impact, {
    this.color = const Color(0xFFFFFFFF),
    this.textScale = 1.0,
  }) : super(position: impact.clone(), priority: 2100000000) {
    // Deterministic sideways drift derived from the spawn point (same hashing
    // scheme as HitBurst) so rapid-fire numbers fan out instead of stacking.
    final h = impact.x.round() * 73856093 ^ impact.y.round() * 19349663;
    _driftX = ((h.abs() % 15) - 7).toDouble() * 2.5;
  }

  /// A plain damage number; [emphasized] renders bigger and amber for
  /// finishing blows.
  factory FloatingDamageText.damage(
    int amount,
    Vector2 impact, {
    bool emphasized = false,
  }) => FloatingDamageText(
    '$amount',
    impact,
    color: emphasized ? Palette.spark : const Color(0xFFFFFFFF),
    textScale: emphasized ? 1.35 : 1.0,
  );

  final String text;
  final Color color;
  final double textScale;

  static const double _life = 0.9;
  static const double _popIn = 0.12;

  late final double _driftX;
  double _t = 0;

  @override
  void update(double dt) {
    _t += dt;
    if (_t >= _life) {
      removeFromParent();
      return;
    }
    final k = _t / _life;
    final rise = (85 * (1 - k) + 20) * dt;
    final riseLogical = rise / (2 * IsometricProjection.vertical);
    position
      ..x -= riseLogical
      ..y -= riseLogical;
    final side = _driftX * (1 - k) * dt / (2 * IsometricProjection.horizontal);
    position
      ..x += side
      ..y -= side;
  }

  @override
  void render(Canvas canvas) {
    final k = _t / _life;
    if (k >= 1) return;

    // Pop in slightly oversized, then settle to normal size.
    final scale = _t < _popIn
        ? 0.5 + 0.65 * (_t / _popIn)
        : 1.15 - 0.15 * ((_t - _popIn) / 0.1).clamp(0.0, 1.0);

    // Hold full opacity briefly, then smoothstep down to zero.
    const fadeStart = 0.35;
    var a = k <= fadeStart ? 1.0 : 1 - (k - fadeStart) / (1 - fadeStart);
    a = a * a * (3 - 2 * a);

    canvas.save();
    IsometricProjection.cancelForUprightDrawing(canvas);
    canvas.scale(scale);
    TextPaint(
      style: TextStyle(
        color: color.withValues(alpha: a.clamp(0.0, 1.0)),
        fontSize: 17 * textScale,
        fontWeight: FontWeight.w800,
        shadows: const [Shadow(color: Color(0xCC000000), blurRadius: 3)],
      ),
    ).render(canvas, text, Vector2.zero(), anchor: Anchor.center);
    canvas.restore();
  }
}
