/// An upright player billboard placed on the isometric ground plane, with a
/// projected contact shadow and a rifle that follows the visible aim angle.
///
/// The same component renders the local player and every remote one. Remote
/// players are smoothly interpolated toward the latest server position so
/// 20 Hz snapshots still look fluid.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flame/components.dart';
import 'package:flame/text.dart';
import 'package:flutter/painting.dart';

import '../../net/protocol.dart';
import '../palette.dart';
import '../render/actor_animation_set.dart';
import '../render/isometric_projection.dart';

/// One timestamped server state for the interpolation buffer.
class _Snap {
  _Snap(this.t, this.x, this.y, this.aim);
  final double t;
  final double x;
  final double y;
  final double aim;
}

class PlayerComponent extends PositionComponent {
  PlayerComponent({
    required this.id,
    required this.isLocal,
    required this.name,
    required this.colorIndex,
    required Vector2 position,
    this.character = Characters.fallback,
  }) : super(
         position: position,
         priority: IsometricProjection.depth(position.x, position.y),
       );

  final String id;
  final bool isLocal;
  String name;
  int colorIndex;

  /// Skin chosen on the character-select screen; doubles as the packed-atlas
  /// kind in [ActorAnimationSet.byKind]. Fixed at join, so set once at spawn.
  final String character;

  // Live gameplay state (server-authoritative for hp/alive).
  double aim = 0;
  int hp = GameConfig.maxHp;
  int maxHp = GameConfig.maxHp;
  bool alive = true;
  bool moving = false;
  bool running = false;
  int kills = 0;

  /// Persistent progression level (server-authoritative), shown on the
  /// nameplate.
  int level = 1;

  // Remote interpolation: a short buffer of timestamped server snapshots.
  // The component is rendered [GameConfig.interpDelay] seconds in the past,
  // interpolating between the two snapshots that bracket that moment — so
  // 20 Hz updates play back as continuous motion with zero jitter.
  final List<_Snap> _snaps = [];
  double _localTime = 0;

  /// Seconds of spawn protection remaining (visual only; server enforces).
  double protection = 0;

  // Animation timers.
  double _bob = 0;
  double _recoil = 0;
  double _hitFlash = 0;
  double _deadT = 0;
  double _attackT = 0;
  double _hitT = 0;
  bool _hitRestart = false;

  static const double _pr = GameConfig.playerRadius;

  /// On-screen sprite cell size (the atlas bakes 128px cells, feet at 0.85).
  static const double spriteSize = 128;

  ActorSpriteDriver? _sprite;

  // Cached paints.
  final Paint _shadow = Paint()
    ..color = Palette.shadow
    ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6);
  final Paint _gunMetal = Paint()..color = const Color(0xFF23262F);
  final Paint _gunDark = Paint()..color = const Color(0xFF14161C);
  late final TextPaint _namePaint = TextPaint(
    style: TextStyle(
      color: isLocal ? const Color(0xFFEAF6FF) : const Color(0xFFC9D3E0),
      fontSize: 12,
      fontWeight: FontWeight.w700,
      shadows: const [Shadow(color: Color(0xE0000000), blurRadius: 3)],
    ),
  );

  /// Push the latest server state into the interpolation buffer.
  void setServerTarget(double x, double y, [double? serverAim]) {
    _snaps.add(_Snap(_localTime, x, y, serverAim ?? aim));
    // Keep ~0.5s of history; far more than interpDelay needs.
    while (_snaps.length > 12) {
      _snaps.removeAt(0);
    }
  }

  /// Hard reposition (spawn, respawn, or zone transfer): no interpolation.
  void teleport(double x, double y) {
    position.setValues(x, y);
    _snaps.clear();
  }

  /// Called when this player fires — kicks recoil and the firing animation.
  void kick() {
    _recoil = 1;
    _attackT = 0.30;
  }

  /// Called when this player takes damage — a white flash + flinch clip.
  void flashHit() {
    _hitFlash = 1;
    _hitT = 0.40;
    _hitRestart = true;
  }

  @override
  void update(double dt) {
    _localTime += dt;
    if (!isLocal) _interpolate();
    if (moving && alive) _bob += dt * (running ? 15 : 10);
    _recoil = math.max(0, _recoil - dt * 6);
    _hitFlash = math.max(0, _hitFlash - dt * 4);
    _attackT = math.max(0, _attackT - dt);
    _hitT = math.max(0, _hitT - dt);
    protection = math.max(0, protection - dt);
    _deadT = alive ? 0 : _deadT + dt;
    priority = IsometricProjection.depth(position.x, position.y);
    _updateSprite(dt);
  }

  /// Drive the atlas animation from the same server-authoritative state the
  /// vector art used: death > firing (stationary) > run > walk > idle, facing
  /// the aim direction.
  void _updateSprite(double dt) {
    final sprite = _sprite ??= switch (ActorAnimationSet.byKind[character]) {
      null => null,
      final set => ActorSpriteDriver(
        set,
        phaseSeed: (id.hashCode & 0xff) * 0.031,
      ),
    };
    if (sprite == null) return;

    // Movement wins over flinch/fire clips so legs never freeze mid-stride;
    // the white flash still reads the damage while moving.
    final ActorState want;
    if (!alive) {
      want = ActorState.death;
    } else if (_hitT > 0 && !moving) {
      want = ActorState.hit;
    } else if (_attackT > 0 && !moving) {
      want = ActorState.attack;
    } else if (moving && running) {
      want = ActorState.run;
    } else if (moving) {
      want = ActorState.walk;
    } else {
      want = ActorState.idle;
    }
    // Held trigger: replay the firing clip once it finishes. A fresh hit
    // restarts the flinch even mid-clip.
    var restart =
        want == ActorState.attack &&
        sprite.state == ActorState.attack &&
        sprite.done &&
        _attackT > 0.25;
    if (want == ActorState.hit) {
      restart = _hitRestart && sprite.state == ActorState.hit;
      _hitRestart = false;
    }
    sprite.drive(
      want,
      dir16FromAngle(IsometricProjection.screenAngle(aim)),
      restart: restart,
    );
    sprite.update(dt);
  }

  /// Sample the snapshot buffer [GameConfig.interpDelay] seconds in the past.
  void _interpolate() {
    if (_snaps.isEmpty) return;
    final rt = _localTime - GameConfig.interpDelay;

    // Find the two snapshots bracketing the render time.
    _Snap? a, b;
    for (var i = _snaps.length - 1; i >= 0; i--) {
      if (_snaps[i].t <= rt) {
        a = _snaps[i];
        b = i + 1 < _snaps.length ? _snaps[i + 1] : null;
        break;
      }
    }

    if (a == null) {
      // Render time predates the whole buffer (just spawned): snap to oldest.
      final s = _snaps.first;
      position.setValues(s.x, s.y);
      aim = s.aim;
      return;
    }
    if (b == null) {
      // Buffer starved (packet gap): hold the newest state rather than
      // extrapolating into a guess.
      position.setValues(a.x, a.y);
      aim = a.aim;
      return;
    }

    final span = b.t - a.t;
    final f = span > 1e-6 ? ((rt - a.t) / span).clamp(0.0, 1.0) : 1.0;
    position.setValues(a.x + (b.x - a.x) * f, a.y + (b.y - a.y) * f);
    aim = _lerpAngle(a.aim, b.aim, f);
  }

  static double _lerpAngle(double a, double b, double t) {
    var d = (b - a) % (2 * math.pi);
    if (d > math.pi) d -= 2 * math.pi;
    if (d < -math.pi) d += 2 * math.pi;
    return a + d * t;
  }

  /// Visual lift of the gun above the logical ground plane — where muzzle
  /// flashes and tracers spawn. Matches the sprite rifle's on-screen height
  /// (~0.36 of the 128 cell); ballistics ([firePoint]) stay in the flat plane.
  static const double muzzleLift = 46.0;

  /// In-plane ballistic muzzle: where a shot starts in the server's flat 2D
  /// world. THIS is what goes over the wire and drives hit math, so client
  /// tracers and server rays trace the same line.
  Vector2 firePoint() {
    const muzzleDist = 30.0;
    const sideOffset = 4.0;
    final c = math.cos(aim), s = math.sin(aim);
    return Vector2(
      position.x + c * muzzleDist - s * sideOffset,
      position.y + s * muzzleDist + c * sideOffset,
    );
  }

  /// World-space position of the gun muzzle (for spawning shot effects):
  /// the ballistic [firePoint] raised to gun height.
  Vector2 muzzleWorld() => IsometricProjection.lift(firePoint(), muzzleLift);

  @override
  void render(Canvas canvas) {
    // Ground shadow (stays flat; grows a touch when dead).
    canvas.drawOval(
      Rect.fromCenter(
        center: const Offset(0, 3),
        width: _pr * 2 * (alive ? 1 : 1.25),
        height: _pr * 0.8,
      ),
      _shadow,
    );

    // Actors are billboarded: their feet follow the diamond projection while
    // the character art and UI remain upright and undistorted.
    canvas.save();
    IsometricProjection.cancelForUprightDrawing(canvas);

    final sprite = _sprite;
    if (sprite != null) {
      _renderSprite(canvas, sprite);
      canvas.restore();
      return;
    }

    if (!alive) {
      _renderDead(canvas);
      canvas.restore();
      return;
    }

    final bob = moving ? (math.sin(_bob) * 1.8).abs() : 0.0;
    final lift = 11.0 + bob;

    canvas.save();
    canvas.translate(0, -lift);
    // Recoil pushes the body opposite the aim.
    final rk = _recoil * 4;
    final displayAim = IsometricProjection.screenAngle(aim);
    canvas.translate(-math.cos(displayAim) * rk, -math.sin(displayAim) * rk);

    canvas.save();
    canvas.rotate(displayAim);
    _renderRifle(canvas);
    _renderBody(canvas);
    canvas.restore();

    // Spawn-protection bubble: a pulsing double ring that fades in its last
    // half-second so its expiry is readable at a glance.
    if (protection > 0) {
      final fade = (protection / 0.5).clamp(0.0, 1.0);
      final pulse = 1 + 0.05 * math.sin(_localTime * 9);
      final shield = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = const Color(0xFF6FE3FF).withValues(alpha: 0.75 * fade);
      canvas.drawCircle(Offset.zero, (_pr + 8) * pulse, shield);
      canvas.drawCircle(
        Offset.zero,
        (_pr + 12) * pulse,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = const Color(0xFF6FE3FF).withValues(alpha: 0.3 * fade),
      );
    }
    canvas.restore();

    _renderNameAndHealth(canvas, lift);
    canvas.restore();
  }

  /// Atlas-sprite body: the packed character (rifle attached) with the same
  /// overlays the vector art carried — hit flash, spawn bubble, name, HP.
  void _renderSprite(Canvas canvas, ActorSpriteDriver sprite) {
    if (!alive) {
      // Death clip plays through, then the body fades down like the old wreck.
      final a = (1 - ((_deadT - 0.8) / 1.2) * 0.75).clamp(0.25, 1.0);
      sprite.render(
        canvas,
        spriteSize,
        overridePaint: Paint()..color = Color.fromRGBO(255, 255, 255, a),
      );
      return;
    }

    Paint? tint;
    if (_hitFlash > 0) {
      tint = Paint()
        ..colorFilter = ColorFilter.mode(
          Color.fromRGBO(255, 255, 255, (_hitFlash * 0.8).clamp(0.0, 1.0)),
          BlendMode.srcATop,
        );
    }
    sprite.render(canvas, spriteSize, overridePaint: tint);

    // Spawn-protection bubble: a pulsing double ring that fades in its last
    // half-second so its expiry is readable at a glance.
    if (protection > 0) {
      final fade = (protection / 0.5).clamp(0.0, 1.0);
      final pulse = 1 + 0.05 * math.sin(_localTime * 9);
      final center = Offset(0, -spriteSize * 0.35);
      final shield = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = const Color(0xFF6FE3FF).withValues(alpha: 0.75 * fade);
      canvas.drawCircle(center, spriteSize * 0.34 * pulse, shield);
      canvas.drawCircle(
        center,
        spriteSize * 0.37 * pulse,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = const Color(0xFF6FE3FF).withValues(alpha: 0.3 * fade),
      );
    }

    _renderNameAndHealth(canvas, spriteSize * 0.85 - 22, reticleY: 6);
  }

  void _renderRifle(Canvas canvas) {
    // Stock, receiver, barrel, magazine — drawn along +x (aim direction).
    final stock = RRect.fromRectAndRadius(
      const Rect.fromLTWH(-12, 1, 12, 6),
      const Radius.circular(2),
    );
    canvas.drawRRect(stock, _gunDark);

    final body = RRect.fromRectAndRadius(
      const Rect.fromLTWH(-2, 1.5, 34, 5),
      const Radius.circular(2),
    );
    canvas.drawRRect(body, _gunMetal);

    // Magazine.
    final mag = RRect.fromRectAndRadius(
      const Rect.fromLTWH(6, 5, 6, 9),
      const Radius.circular(1.5),
    );
    canvas.drawRRect(mag, _gunDark);

    // Muzzle tip.
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(30, 2, 5, 4),
        const Radius.circular(1),
      ),
      _gunDark,
    );
  }

  void _renderBody(Canvas canvas) {
    final base = Palette.playerColor(colorIndex);
    final tinted = Color.lerp(base, const Color(0xFFFFFFFF), _hitFlash * 0.75)!;

    // Torso — an ellipse seen from a raised angle.
    final bodyRect = Rect.fromCenter(
      center: Offset.zero,
      width: 30,
      height: 26,
    );
    final grad = Paint()
      ..shader = ui.Gradient.linear(const Offset(0, -13), const Offset(0, 13), [
        Color.lerp(tinted, const Color(0xFFFFFFFF), 0.22)!,
        Color.lerp(tinted, const Color(0xFF000000), 0.28)!,
      ]);
    canvas.drawOval(bodyRect, grad);
    canvas.drawOval(
      bodyRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = Color.lerp(base, const Color(0xFF000000), 0.45)!,
    );

    // Hands gripping toward the gun.
    final hand = Paint()..color = const Color(0xFF2A2E38);
    canvas.drawCircle(const Offset(8, 4), 3.4, hand);
    canvas.drawCircle(const Offset(2, -2), 3.4, hand);

    // Head, nudged toward the aim side.
    final head = Paint()
      ..color = Color.lerp(tinted, const Color(0xFFFFFFFF), 0.35)!;
    canvas.drawCircle(const Offset(4, 0), 7, head);
    canvas.drawCircle(
      const Offset(4, 0),
      7,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = Color.lerp(base, const Color(0xFF000000), 0.5)!,
    );
  }

  void _renderDead(Canvas canvas) {
    final a = (1 - (_deadT / 1.2)).clamp(0.25, 1.0);
    final base = Palette.playerColor(colorIndex).withValues(alpha: 0.4 * a);
    canvas.drawCircle(const Offset(0, -2), _pr * 0.8, Paint()..color = base);
    final cross = Paint()
      ..color = Palette.blood.withValues(alpha: a)
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(const Offset(-7, -9), const Offset(7, 5), cross);
    canvas.drawLine(const Offset(7, -9), const Offset(-7, 5), cross);
  }

  void _renderNameAndHealth(Canvas canvas, double lift, {double? reticleY}) {
    final topY = -(lift + 30);

    // Name, prefixed with the persistent progression level.
    _namePaint.render(
      canvas,
      'Lv$level · $name',
      Vector2(0, topY - 12),
      anchor: Anchor.center,
    );

    // Health bar.
    const w = 40.0, h = 5.0;
    final barTop = topY - 2;
    final bg = RRect.fromRectAndRadius(
      Rect.fromLTWH(-w / 2, barTop, w, h),
      const Radius.circular(2.5),
    );
    canvas.drawRRect(bg, Paint()..color = const Color(0xCC101318));

    final frac = (hp / maxHp).clamp(0.0, 1.0);
    final hpColor = frac > 0.5
        ? Color.lerp(
            const Color(0xFFFFC24D),
            const Color(0xFF7CE38B),
            (frac - 0.5) * 2,
          )!
        : Color.lerp(
            const Color(0xFFF0463c),
            const Color(0xFFFFC24D),
            frac * 2,
          )!;
    if (frac > 0) {
      final fill = RRect.fromRectAndRadius(
        Rect.fromLTWH(-w / 2, barTop, w * frac, h),
        const Radius.circular(2.5),
      );
      canvas.drawRRect(fill, Paint()..color = hpColor);
    }
    canvas.drawRRect(
      bg,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = const Color(0x66000000),
    );

    // Local player gets a small aim reticle ring so you can find yourself.
    if (isLocal) {
      canvas.drawCircle(
        Offset(0, reticleY ?? (lift + 6)),
        _pr + 6,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = Palette.playerColor(colorIndex).withValues(alpha: 0.5),
      );
    }
  }
}
