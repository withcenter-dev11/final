/// A hostile AI mob billboard on the isometric ground plane: a hovering
/// angular hull with a glowing eye that faces wherever the mob is headed.
///
/// The server owns the sim — spawning, chasing, damage — and this component
/// only plays back snapshot state, interpolated exactly like remote players.
/// It reuses the arena's juice language: a 100 ms absolute-white flash on
/// damage and a collapse-and-fade wreck when destroyed.
library;

import 'dart:math' as math;
import 'dart:ui' hide TextStyle;

import 'package:flame/components.dart';
import 'package:flame/text.dart';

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

class MobComponent extends PositionComponent {
  MobComponent(MobState state)
    : id = state.id,
      type = state.kind,
      level = state.level,
      maxHp = state.maxHp,
      hp = state.hp,
      super(
        position: Vector2(state.x, state.y),
        priority: IsometricProjection.depth(state.x, state.y),
      );

  final String id;
  final MobType type;
  final int level; // fixed at spawn; scales the hp pool (see MobType)
  final int maxHp; // type hp at this mob's level — the hp bar's full mark
  int hp;
  bool alive = true;
  bool moving = false;

  /// Packed atlas per mob type ([ActorAnimationSet.byKind]); a type without
  /// its atlas loaded falls back to the vector hull below. The bossmob
  /// atlas belongs to the boss alone — the Brute reuses the droid rig big.
  static const Map<String, String> atlasByType = {
    'Drone': 'exosuit_with_staff',
    'Droid': 'droid_with_weapon',
    'Brute': 'droid_with_weapon',
    'Boss': 'bossmob',
  };

  /// On-screen sprite cell size, scaled so bigger types read bigger
  /// (the atlas bakes 128px cells; Droid radius 20 is the 1:1 reference).
  double get spriteSize => 128.0 * type.radius / 20.0;

  ActorSpriteDriver? _sprite;
  double _attackT = 0;
  double _hitT = 0;
  bool _hitRestart = false;

  /// How long a hit holds the hull at absolute solid white.
  static const double flashDuration = 0.10;
  static const double _wreckLife = 0.9;
  static const double _materialize = 0.25;

  double aim = 0;

  final List<_Snap> _snaps = [];
  double _localTime = 0;
  double _flash = 0;
  double _deadT = 0;
  double _hover = 0;
  double _spawnT = 0;

  bool get isFlashing => _flash > 0;

  /// Per-type accent: chaff is amber, the mid-tier burns orange, heavies
  /// (and the boss) red.
  Color get _accent => switch (type.name) {
    'Drone' => Palette.spark,
    'Brute' || 'Boss' => Palette.blood,
    _ => Palette.muzzleEmber,
  };

  /// Name/level tag drawn over the hp bar; built once — a mob's level never
  /// changes after spawn.
  late final TextPaint _tag = TextPaint(
    style: TextStyle(
      color: type.boss ? Palette.spark : const Color(0xB3FFFFFF),
      fontSize: type.boss ? 11 : 8.5,
      fontWeight: type.boss ? FontWeight.w800 : FontWeight.w600,
      letterSpacing: type.boss ? 1.2 : 0.4,
      shadows: const [Shadow(color: Color(0xCC000000), blurRadius: 2)],
    ),
  );

  String get _tagText => type.boss ? 'BOSS  LV $level' : 'Lv $level';

  final Paint _shadow = Paint()
    ..color = Palette.shadow
    ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6);

  /// Push the latest server state into the interpolation buffer.
  void setServerTarget(double x, double y, double serverAim) {
    _snaps.add(_Snap(_localTime, x, y, serverAim));
    while (_snaps.length > 12) {
      _snaps.removeAt(0);
    }
  }

  /// Called when a bullet lands — the 100 ms white flash + flinch clip.
  void flashHit() {
    _flash = flashDuration;
    _hitT = 0.35;
    _hitRestart = true;
  }

  /// Called when this mob lands a claw on a player — plays the swing clip.
  void playAttack() => _attackT = 0.8;

  /// Play the destruction collapse, then remove from the world.
  void die() {
    if (!alive) return;
    alive = false;
    _deadT = 0;
  }

  @override
  void update(double dt) {
    _localTime += dt;
    _hover += dt * (2.0 + 24 / type.radius);
    _spawnT = math.min(_materialize, _spawnT + dt);
    _flash = math.max(0, _flash - dt);
    _attackT = math.max(0, _attackT - dt);
    _hitT = math.max(0, _hitT - dt);
    if (alive) {
      _interpolate();
    } else {
      _deadT += dt;
      if (_deadT >= _wreckLife) removeFromParent();
    }
    priority = IsometricProjection.depth(position.x, position.y);
    _updateSprite(dt);
  }

  /// Drive the atlas animation from snapshot state: death > claw swing >
  /// walk > idle, facing the server's heading.
  void _updateSprite(double dt) {
    final sprite = _sprite ??=
        switch (ActorAnimationSet.byKind[atlasByType[type.name] ?? '']) {
          null => null,
          final set => ActorSpriteDriver(
            set,
            phaseSeed: (id.hashCode & 0xff) * 0.031,
          ),
        };
    if (sprite == null) return;

    // Movement wins over the flinch so a chasing mob never freezes
    // mid-stride; the white flash still reads the damage while moving.
    final ActorState want;
    if (!alive) {
      want = ActorState.death;
    } else if (_attackT > 0) {
      want = ActorState.attack;
    } else if (_hitT > 0 && !moving) {
      want = ActorState.hit;
    } else if (moving) {
      want = ActorState.walk;
    } else {
      want = ActorState.idle;
    }
    var restart = false;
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

  /// Sample the snapshot buffer [GameConfig.interpDelay] seconds in the past
  /// (same playback rules as remote players).
  void _interpolate() {
    if (_snaps.isEmpty) return;
    final rt = _localTime - GameConfig.interpDelay;

    _Snap? a, b;
    for (var i = _snaps.length - 1; i >= 0; i--) {
      if (_snaps[i].t <= rt) {
        a = _snaps[i];
        b = i + 1 < _snaps.length ? _snaps[i + 1] : null;
        break;
      }
    }

    if (a == null) {
      final s = _snaps.first;
      position.setValues(s.x, s.y);
      aim = s.aim;
      return;
    }
    if (b == null) {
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

  @override
  void render(Canvas canvas) {
    final k = type.radius / 20; // hull drawn at Droid size, scaled per type

    canvas.drawOval(
      Rect.fromCenter(
        center: const Offset(0, 3),
        width: type.radius * 2,
        height: type.radius * 0.8,
      ),
      _shadow,
    );

    canvas.save();
    IsometricProjection.cancelForUprightDrawing(canvas);

    final sprite = _sprite;
    if (sprite != null) {
      _renderSprite(canvas, sprite);
      canvas.restore();
      return;
    }

    if (!alive) {
      _renderWreck(canvas, k);
      canvas.restore();
      return;
    }

    final lift = 12.0 + math.sin(_hover) * 2;
    final punch = 1 + (_flash / flashDuration) * 0.08;
    final popIn = 0.4 + 0.6 * (_spawnT / _materialize);

    canvas.save();
    canvas.translate(0, -lift);
    canvas.scale(k * punch * popIn);
    canvas.rotate(IsometricProjection.screenAngle(aim));
    _renderHull(canvas);
    canvas.restore();

    _renderHpBar(canvas, lift);
    canvas.restore();
  }

  /// Atlas-sprite body with the same juice as the vector hull: materialize
  /// pop-in, absolute-white hit flash, and a fade-out wreck.
  void _renderSprite(Canvas canvas, ActorSpriteDriver sprite) {
    if (!alive) {
      // Death clip plays through (~0.8s) while the body fades away.
      final f = (1 - _deadT / _wreckLife).clamp(0.0, 1.0);
      final a = (0.35 + 0.65 * f).clamp(0.0, 1.0);
      sprite.render(
        canvas,
        spriteSize,
        overridePaint: Paint()..color = Color.fromRGBO(255, 255, 255, a),
      );
      return;
    }

    final popIn = 0.4 + 0.6 * (_spawnT / _materialize);
    final punch = 1 + (_flash / flashDuration) * 0.08;

    Paint? tint;
    if (isFlashing) {
      tint = Paint()
        ..colorFilter = const ColorFilter.mode(
          Color(0xFFFFFFFF),
          BlendMode.srcATop,
        );
    }

    canvas.save();
    canvas.scale(popIn * punch); // scales around the feet on the ground
    sprite.render(canvas, spriteSize, overridePaint: tint);
    canvas.restore();

    _renderHpBar(canvas, spriteSize * 0.88 - type.radius - 14);
  }

  /// Angular hull drawn along +x (facing direction) at Droid scale.
  void _renderHull(Canvas canvas) {
    final flashing = isFlashing;
    const white = Color(0xFFFFFFFF);
    const hullTop = Color(0xFF3A4152);
    const hullBottom = Color(0xFF191D28);

    final hull = Path()
      ..moveTo(17, 0) // nose
      ..lineTo(6, -11)
      ..lineTo(-12, -13)
      ..lineTo(-16, 0)
      ..lineTo(-12, 13)
      ..lineTo(6, 11)
      ..close();

    // While flashing, every fill and stroke renders absolute solid white.
    final body = Paint();
    if (flashing) {
      body.color = white;
    } else {
      body.shader = Gradient.linear(const Offset(0, -13), const Offset(0, 13), [
        hullTop,
        hullBottom,
      ]);
    }
    canvas.drawPath(hull, body);
    canvas.drawPath(
      hull,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = flashing
            ? white
            : Color.lerp(_accent, const Color(0xFF000000), 0.35)!,
    );

    // Twin thruster pods trailing the hull.
    final pod = Paint()..color = flashing ? white : hullBottom;
    canvas.drawCircle(const Offset(-13, -8), 3.4, pod);
    canvas.drawCircle(const Offset(-13, 8), 3.4, pod);

    // The eye: a glowing core near the nose, hot when flashing.
    if (!flashing) {
      canvas.drawCircle(
        const Offset(8, 0),
        6.5,
        Paint()
          ..color = _accent.withValues(alpha: 0.45)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
      );
    }
    canvas.drawCircle(
      const Offset(8, 0),
      3.6,
      Paint()..color = flashing ? white : _accent,
    );
    canvas.drawCircle(
      const Offset(8, 0),
      1.6,
      Paint()..color = flashing ? white : Palette.muzzleCore,
    );
  }

  void _renderWreck(Canvas canvas, double k) {
    final f = (1 - _deadT / _wreckLife).clamp(0.0, 1.0);
    canvas.save();
    // The hover dies: the hull drops flat and squashes as it fades out.
    canvas.translate(0, -12 * f);
    canvas.scale(k * (1 + 0.25 * (1 - f)), k * (0.35 + 0.65 * f));
    canvas.rotate(aim);
    canvas.drawCircle(
      Offset.zero,
      15,
      Paint()..color = const Color(0xFF191D28).withValues(alpha: 0.8 * f),
    );
    canvas.drawCircle(
      const Offset(4, 0),
      5,
      Paint()..color = _accent.withValues(alpha: 0.7 * f),
    );
    canvas.restore();
  }

  void _renderHpBar(Canvas canvas, double lift) {
    final w = math.max(30.0, type.radius * 2);
    final h = type.boss ? 6.0 : 4.0;
    final barTop = -(lift + type.radius + 14);
    final bg = RRect.fromRectAndRadius(
      Rect.fromLTWH(-w / 2, barTop, w, h),
      const Radius.circular(2),
    );
    canvas.drawRRect(bg, Paint()..color = const Color(0xCC101318));

    final frac = (hp / maxHp).clamp(0.0, 1.0);
    if (frac > 0) {
      final fill = RRect.fromRectAndRadius(
        Rect.fromLTWH(-w / 2, barTop, w * frac, h),
        const Radius.circular(2),
      );
      canvas.drawRRect(
        fill,
        Paint()..color = Color.lerp(Palette.blood, _accent, frac)!,
      );
    }
    canvas.drawRRect(
      bg,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = const Color(0x66000000),
    );

    _tag.render(
      canvas,
      _tagText,
      Vector2(0, barTop - 2),
      anchor: Anchor.bottomCenter,
    );
  }
}
