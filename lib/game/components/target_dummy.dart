/// A stationary upright practice target on the isometric ground plane: a
/// lifted steel body with a bullseye plate and a projected contact shadow.
///
/// On damage it flashes absolute solid white for 100 ms, punches slightly in
/// scale, and emits a [FloatingDamageText] at the impact coordinate. At zero
/// hp it collapses for a moment, then pops back up at full health.
library;

import 'dart:math' as math;
import 'dart:ui';

import 'package:flame/components.dart';

import '../../net/protocol.dart';
import '../effects/floating_damage_text.dart';
import '../palette.dart';
import '../render/isometric_projection.dart';

class TargetDummy extends PositionComponent {
  TargetDummy({required Vector2 position})
    : super(
        position: position,
        priority: IsometricProjection.depth(position.x, position.y),
      );

  /// How long a hit holds the body at absolute solid white.
  static const double flashDuration = 0.10;
  static const double radius = 22;
  static const double _resetDelay = 2.5;
  static const double _lift = 10;

  static const Color _steel = Color(0xFF97A1B4);
  static const Color _steelDark = Color(0xFF39404E);
  static const Color _ringLight = Color(0xFFF2F5FA);
  static const Color _white = Color(0xFFFFFFFF);

  int hp = GameConfig.maxHp;
  bool alive = true;

  double _flash = 0;
  double _downT = 0;
  double _pop = 1; // 0 -> 1 scale-in after a reset

  bool get isFlashing => _flash > 0;

  final Paint _shadow = Paint()
    ..color = Palette.shadow
    ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6);

  /// Apply [amount] damage. Triggers the white flash and spawns a
  /// [FloatingDamageText] at [impact] (world coordinates).
  void takeDamage(int amount, {Vector2? impact}) {
    if (!alive) return;
    hp = math.max(0, hp - amount);
    _flash = flashDuration;
    final broke = hp == 0;
    parent?.add(
      FloatingDamageText.damage(
        amount,
        impact ?? (position - Vector2(0, radius)),
        emphasized: broke,
      ),
    );
    if (broke) {
      alive = false;
      _flash = 0;
      _downT = 0;
    }
  }

  @override
  void update(double dt) {
    _flash = math.max(0, _flash - dt);
    if (_pop < 1) _pop = math.min(1, _pop + dt * 5);
    if (!alive) {
      _downT += dt;
      if (_downT >= _resetDelay) {
        alive = true;
        hp = GameConfig.maxHp;
        _pop = 0;
      }
    }
  }

  @override
  void render(Canvas canvas) {
    // Ground shadow stays put — only the body flashes/collapses.
    canvas.drawOval(
      Rect.fromCenter(
        center: const Offset(0, 3),
        width: radius * 2,
        height: radius * 0.8,
      ),
      _shadow,
    );

    canvas.save();
    IsometricProjection.cancelForUprightDrawing(canvas);

    if (!alive) {
      _renderDown(canvas);
      canvas.restore();
      return;
    }

    final flashing = isFlashing;
    final punch = 1 + (_flash / flashDuration) * 0.08;
    final scale = punch * (0.7 + 0.3 * _pop);

    canvas.save();
    canvas.translate(0, -_lift);
    canvas.scale(scale);

    // While flashing, every fill and stroke renders absolute solid white.
    final bodyRect = Rect.fromCenter(
      center: Offset.zero,
      width: 42,
      height: 36,
    );
    final body = Paint();
    if (flashing) {
      body.color = _white;
    } else {
      body.shader = Gradient.linear(const Offset(0, -18), const Offset(0, 18), [
        Color.lerp(_steel, _white, 0.18)!,
        Color.lerp(_steel, const Color(0xFF000000), 0.25)!,
      ]);
    }
    canvas.drawOval(bodyRect, body);
    canvas.drawOval(
      bodyRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = flashing ? _white : _steelDark,
    );

    // Bullseye plate.
    void ring(double r, Color c) => canvas.drawCircle(
      const Offset(0, -2),
      r,
      Paint()..color = flashing ? _white : c,
    );
    ring(10, _ringLight);
    ring(6.5, Palette.blood);
    ring(2.8, _ringLight);

    canvas.restore();

    _renderHpBar(canvas);
    canvas.restore();
  }

  void _renderDown(Canvas canvas) {
    final a = (1 - _downT / _resetDelay).clamp(0.25, 1.0).toDouble();
    canvas.drawCircle(
      const Offset(0, -2),
      radius * 0.8,
      Paint()..color = _steel.withValues(alpha: 0.35 * a),
    );
    final cross = Paint()
      ..color = _steelDark.withValues(alpha: a)
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(const Offset(-7, -9), const Offset(7, 5), cross);
    canvas.drawLine(const Offset(7, -9), const Offset(-7, 5), cross);
  }

  void _renderHpBar(Canvas canvas) {
    const w = 40.0, h = 5.0;
    const barTop = -(_lift + 30);
    final bg = RRect.fromRectAndRadius(
      const Rect.fromLTWH(-w / 2, barTop, w, h),
      const Radius.circular(2.5),
    );
    canvas.drawRRect(bg, Paint()..color = const Color(0xCC101318));

    final frac = (hp / GameConfig.maxHp).clamp(0.0, 1.0);
    if (frac > 0) {
      final fill = RRect.fromRectAndRadius(
        Rect.fromLTWH(-w / 2, barTop, w * frac, h),
        const Radius.circular(2.5),
      );
      canvas.drawRRect(
        fill,
        Paint()
          ..color = Color.lerp(
            const Color(0xFFF0463C),
            const Color(0xFF7CE38B),
            frac,
          )!,
      );
    }
    canvas.drawRRect(
      bg,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = const Color(0x66000000),
    );
  }
}
