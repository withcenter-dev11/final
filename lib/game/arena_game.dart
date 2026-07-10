/// The FlameGame that runs the arena: world + camera, local input, shooting,
/// effects, screen shake, and all of the multiplayer wiring.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flame/components.dart' hide Timer;
import 'package:flame/game.dart';
import 'package:flame/input.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show KeyEventResult;

import '../net/net_client.dart';
import '../net/protocol.dart';
import '../net/sim.dart';
import '../net/zones.dart';
import 'audio.dart';
import 'components/ground.dart';
import 'components/mob_component.dart';
import 'components/obstacle.dart';
import 'components/player_component.dart';
import 'components/portal_pad.dart';
import 'components/safe_zone_pad.dart';
import 'components/target_dummy.dart';
import 'effects/bullet_tracer.dart';
import 'effects/camera_shake.dart';
import 'effects/floating_damage_text.dart';
import 'effects/muzzle_flash.dart';
import 'effects/spark_spatter.dart';
import 'game_stats.dart';
import 'palette.dart';
import 'render/actor_animation_set.dart';
import 'render/isometric_projection.dart';

class ArenaGame extends FlameGame<IsometricWorld> with KeyboardEvents {
  ArenaGame({
    required this.net,
    required this.playerName,
    required this.serverUrl,
    required this.stats,
    this.character = Characters.fallback,
  }) : super(world: IsometricWorld());

  final NetClient net;
  final String playerName;
  final String serverUrl;
  final GameStats stats;

  /// Skin picked on the character-select screen; sent with the join message
  /// and used to render the local player.
  final String character;

  final Map<String, PlayerComponent> _players = {};
  PlayerComponent? _me;

  // Server-driven AI mobs, keyed by mob id, synced from snapshots.
  final Map<String, MobComponent> _mobs = {};

  /// The zone we're currently in, as shipped by the server (welcome /
  /// zoneChange). Drives prediction collision, camera clamps, and visuals.
  ZoneMap _map = ZoneMap.arena;

  // Everything zone-specific in the world tree (ground, walls, portals,
  // dummies) so a zone change can tear it down and rebuild.
  final List<Component> _mapComponents = [];

  // Input state.
  final Set<LogicalKeyboardKey> _keys = {};
  final Vector2 _mouseScreen = Vector2.zero();
  bool _firing = false;
  double _aim = 0;

  // Weapon state (client-side gating).
  double _cooldown = 0;
  double _reloadTimer = 0;
  int _ammo = GameConfig.magazine;
  bool _reloading = false;

  // Attribute allocations, mirrored from the server (welcome/attrs). Drives
  // the AGI speed bonus and the END stamina pool locally; DMG and VIT only
  // ever matter on the server.
  Attrs _attrs = Attrs();

  // Stamina: sprint drains, everything else refills. An empty tank flips
  // [_sprintLocked] until the gauge climbs back over the re-engage floor,
  // so holding shift at zero can't chatter sprint on and off.
  double _stamina = GameConfig.maxStamina;
  bool _sprintLocked = false;

  // Practice dummies — client-side props, not part of the server sim.
  final List<TargetDummy> _dummies = [];

  // Timers for periodic work in update().
  double _pingTimer = 0;
  double _stepTimer = 0;

  // Reconnect state.
  int _reconnectAttempt = 0;
  Timer? _reconnectTimer;

  final math.Random _rng = math.Random();

  static const double _zoom = 1.15;

  @override
  Color backgroundColor() => const Color(0xFF0C0E15);

  @override
  Future<void> onLoad() async {
    // Packed sprite atlases for players and mobs, before anything can spawn.
    // A missing/failed atlas just means that actor keeps its vector art.
    // Every playable skin loads up front — remote players can wear any of
    // them and atlases must be ready before the first snapshot spawns them.
    await ActorAnimationSet.preload({
      ...Characters.all,
      ...MobComponent.atlasByType.values,
    });

    // The world (ground, walls, portals, props) is built per zone once the
    // server's welcome tells us which map we're standing in — see
    // [_buildWorld]. Until then the connection overlay covers the void.
    camera.viewfinder
      ..zoom = _zoom
      ..anchor = Anchor.center
      ..position = IsometricProjection.point(
        GameConfig.worldW / 2,
        GameConfig.worldH / 2,
      );

    // Audio is best-effort; a failure must never block the game.
    await Sfx.init();
    Sfx.startAmbient();

    // Wire handlers BEFORE connecting so the welcome message isn't missed.
    _wireNet();
    stats.connection.value = 'connecting';
    try {
      await net.connect(serverUrl, playerName, character: character);
    } catch (e) {
      stats.connection.value = 'error';
      stats.connectionError.value = e.toString();
    }
  }

  @override
  void onRemove() {
    _reconnectTimer?.cancel();
    Sfx.stopAmbient();
    super.onRemove();
  }

  /// Tear down the previous zone's static world and raise [map]'s: ground
  /// bake, cover walls, portal pads, and (arena only) the practice dummies.
  void _buildWorld(ZoneMap map) {
    _map = map;
    for (final c in _mapComponents) {
      c.removeFromParent();
    }
    _mapComponents.clear();
    _dummies.clear();

    _mapComponents.add(Ground(map));
    _mapComponents.addAll(Obstacle.all(map));
    _mapComponents.addAll(map.portals.map(PortalPad.new));
    _mapComponents.addAll(SafeZonePad.all(map));
    if (map.id == ZoneMap.defaultZoneId) {
      for (final p in [
        Vector2(860, 620),
        Vector2(1420, 620),
        Vector2(1200, 1180),
      ]) {
        final dummy = TargetDummy(position: p);
        _dummies.add(dummy);
        _mapComponents.add(dummy);
      }
    }
    for (final c in _mapComponents) {
      world.add(c);
    }
    stats.zoneName.value = map.name;
  }

  void _wireNet() {
    stats.onSpendAttribute = net.spendAttr;
    net.onWelcome = (id, map, sx, sy, players, xp, level, xpNext) {
      stats.connection.value = 'connected';
      stats.playerId.value = id;
      _reconnectAttempt = 0;

      _buildWorld(map);

      // Reconnect-safe: drop any stale components from a previous session.
      for (final c in _players.values) {
        c.removeFromParent();
      }
      _players.clear();
      _me = null;
      for (final m in _mobs.values) {
        m.removeFromParent();
      }
      _mobs.clear();

      // Seed existing players.
      for (final p in players) {
        if (p.id == id) continue;
        _spawnPlayer(p, isLocal: false);
      }
      // Local player.
      final mine = players.firstWhere(
        (p) => p.id == id,
        orElse: () => PlayerState(id: id, name: playerName, x: sx, y: sy),
      );
      mine.name = playerName;
      mine.character = character;
      _me = _spawnPlayer(mine, isLocal: true);
      _me!
        ..teleport(sx, sy)
        ..protection = GameConfig.spawnProtection;
      camera.viewfinder.position = IsometricProjection.point(sx, sy);
      stats
        ..playersOnline.value = _players.length
        ..alive.value = true
        ..hp.value = mine.hp
        ..maxHp.value = Progression.maxHpForLevel(level)
        ..xp.value = xp
        ..level.value = level
        ..xpNext.value = xpNext;
      _ammo = GameConfig.magazine;
      _reloading = false;
      stats.ammo.value = _ammo;
      stats.reloading.value = false;
    };

    net.onInventory = (gold, potions, maxHp) {
      stats
        ..gold.value = gold
        ..potions.value = potions
        ..maxHp.value = maxHp;
    };

    net.onLoot = (goldGain, gold, potionGain, potions, x, y) {
      stats
        ..gold.value = gold
        ..potions.value = potions;
      final parts = <String>[
        if (goldGain > 0) '+$goldGain GOLD',
        if (potionGain > 0) '+$potionGain POTION${potionGain == 1 ? '' : 'S'}',
      ];
      if (parts.isNotEmpty) stats.pushNotice(parts.join('  •  '));
      // A potion drop also marks the fallen mob itself — an unmissable
      // heal-green floater right where the kill landed.
      if (potionGain > 0 && x != null && y != null) {
        world.add(
          FloatingDamageText(
            '+$potionGain POTION${potionGain == 1 ? '' : 'S'}',
            Vector2(x, y - 26),
            color: const Color(0xFF77D79B),
            textScale: 1.2,
          ),
        );
      }
    };

    net.onPotion = (ok, reason, healed, hp, maxHp, potions, gold, cooldown) {
      stats
        ..hp.value = hp
        ..maxHp.value = maxHp
        ..potions.value = potions
        ..gold.value = gold
        ..potionCooldown.value = cooldown;
      _me?.hp = hp;
      if (ok) {
        stats.pushNotice('POTION RESTORED $healed HP');
        final me = _me;
        if (me != null) {
          world.add(
            FloatingDamageText(
              '+$healed HP',
              Vector2(me.position.x, me.position.y - 48),
              color: const Color(0xFF77D79B),
              textScale: 1.15,
            ),
          );
        }
        Sfx.ui();
      } else if (reason != null) {
        stats.pushNotice(reason, good: false);
      }
    };

    net.onNotice = (text, good) {
      if (text.isNotEmpty) stats.pushNotice(text, good: good);
    };

    net.onAttrs = (ok, reason, attrs, unspent, maxHp, hp) {
      _attrs = attrs;
      final newMaxStamina = Progression.maxStaminaFor(attrs);
      if (hp == null) {
        // Seed from the welcome message: a fresh session starts full.
        _stamina = newMaxStamina;
      } else {
        // A spent END point arrives filled, mirroring the VIT heal.
        _stamina = (_stamina + (newMaxStamina - stats.maxStamina.value)).clamp(
          0,
          newMaxStamina,
        );
      }
      stats
        ..attrs.value = attrs
        ..attrPoints.value = unspent
        ..maxHp.value = maxHp
        ..maxStamina.value = newMaxStamina
        ..stamina.value = _stamina;
      if (hp != null) {
        stats.hp.value = hp;
        _me?.hp = hp;
        if (ok) Sfx.ui();
      }
      if (!ok && reason != null) stats.pushNotice(reason, good: false);
    };

    net.onPurchase = (ok, reason, gold, potions) {
      stats
        ..gold.value = gold
        ..potions.value = potions;
      stats.pushNotice(
        ok ? 'PURCHASED 1 HEALTH POTION' : (reason ?? 'Purchase failed.'),
        good: ok,
      );
      if (ok) Sfx.ui();
    };

    net.onZoneChange = (map, x, y, players) {
      _buildWorld(map);
      // The old zone's population is gone from our world; the new zone's
      // seed list stands in until snapshots take over.
      _players.removeWhere((id, c) {
        if (c.isLocal) return false;
        c.removeFromParent();
        return true;
      });
      for (final m in _mobs.values) {
        m.removeFromParent();
      }
      _mobs.clear();
      for (final p in players) {
        if (p.id == net.myId) continue;
        _spawnPlayer(p, isLocal: false);
      }
      final me = _me;
      if (me != null) {
        me
          ..teleport(x, y)
          ..protection = GameConfig.spawnProtection;
        camera.viewfinder.position = IsometricProjection.point(x, y);
      }
      Sfx.ui();
    };

    net.onSnapshot = (players, mobs, leaderboard, online) {
      stats
        ..playersOnline.value = online
        ..leaderboard.value = leaderboard;

      final seen = <String>{};
      for (final p in players) {
        seen.add(p.id);
        final existing = _players[p.id];
        if (existing == null) {
          _spawnPlayer(p, isLocal: p.id == net.myId);
          continue;
        }
        if (existing.isLocal) {
          // Movement is client-predicted, server-validated. A small gap to
          // the server's position is just in-flight latency; past
          // [reconcileDistance] the server has vetoed something (wall,
          // speed cap, stale input) — adopt its truth.
          if (p.alive && existing.alive) {
            final gx = p.x - existing.position.x;
            final gy = p.y - existing.position.y;
            if (gx * gx + gy * gy > reconcileDistance * reconcileDistance) {
              existing.teleport(p.x, p.y);
            }
          }
          existing.hp = p.hp;
          existing.maxHp = p.maxHp;
          existing.alive = p.alive;
          existing.kills = p.kills;
          existing.level = p.level;
          stats.hp.value = p.hp;
          stats.maxHp.value = p.maxHp;
          stats.kills.value = p.kills;
          stats.deaths.value = p.deaths;
        } else {
          existing
            ..setServerTarget(p.x, p.y, p.aim)
            ..hp = p.hp
            ..maxHp = p.maxHp
            ..alive = p.alive
            ..moving = p.moving
            ..running = p.running
            ..name = p.name
            ..colorIndex = p.color
            ..kills = p.kills
            ..level = p.level;
        }
      }
      // Drop anyone no longer present (left, died elsewhere, or simply
      // walked out of our area of interest).
      final gone = _players.keys.where((id) => !seen.contains(id)).toList();
      for (final id in gone) {
        if (_players[id]?.isLocal ?? false) continue;
        _players.remove(id)?.removeFromParent();
      }

      // Mobs ride the same snapshot: spawn the new, steer the known, and
      // drop the vanished. Destroyed mobs are already out of [_mobs] (see
      // onMobKill), so their wreck animation is never cut short here.
      final mobsSeen = <String>{};
      for (final m in mobs) {
        mobsSeen.add(m.id);
        final existing = _mobs[m.id];
        if (existing == null) {
          final comp = MobComponent(m);
          _mobs[m.id] = comp;
          world.add(comp);
          continue;
        }
        existing
          ..setServerTarget(m.x, m.y, m.aim)
          ..hp = m.hp
          ..moving = m.moving;
      }
      final goneMobs = _mobs.keys
          .where((id) => !mobsSeen.contains(id))
          .toList();
      for (final id in goneMobs) {
        _mobs.remove(id)?.removeFromParent();
      }
    };

    net.onMobHit = (id, by, dmg, hp, x, y, hitZone) {
      final mob = _mobs[id];
      mob
        ?..hp = hp
        ..flashHit();
      final shooter = _players[by];
      final impactAngle = shooter != null
          ? math.atan2(y - shooter.position.y, x - shooter.position.x)
          : 0.0;
      world.add(
        SparkSpatterFX(
          Vector2(x, y),
          impactAngle: impactAngle,
          blood: false,
          seed: dmg * 31 + hp,
        ),
      );
      world.add(
        FloatingDamageText(
          hitZone == HitZone.head ? 'HEAD  $dmg' : '$dmg',
          Vector2(x, y - 10),
          color: hitZone == HitZone.head
              ? const Color(0xFFFFC24D)
              : const Color(0xFFFFFFFF),
          textScale: hitZone == HitZone.head
              ? 1.35
              : (by == net.myId ? 1.1 : 0.9),
        ),
      );
      if (by == net.myId) {
        stats.bumpHitMarker();
        Sfx.hitmarker();
      }
    };

    net.onMobKill = (id, by) {
      final mob = _mobs.remove(id);
      mob?.die(); // plays the wreck collapse, then removes itself
      stats.pushKill(
        KillFeedEntry(_nameOf(by), mob?.type.name ?? 'a mob', by == net.myId),
      );
      if (by == net.myId) Sfx.kill();
    };

    net.onFire = (id, x, y, angle) {
      // Remote shots (our own effects are spawned locally on fire).
      if (id == net.myId) return;
      final shooter = _players[id];
      shooter?.kick();
      _spawnShotEffects(
        Vector2(x, y),
        angle,
        colorIndex: shooter?.colorIndex,
        shooterId: id,
      );
      // Distant gunfire is quieter.
      final me = _me;
      final d = me == null
          ? 1.0
          : ((Vector2(x, y) - me.position).length / GameConfig.bulletRange)
                .clamp(0.0, 1.0);
      Sfx.shot(distance01: d, local: false);
    };

    net.onHit = (target, by, dmg, hp, x, y) {
      final victim = _players[target];
      // The attacker can be a player or a mob (claw swipes reuse this path).
      _mobs[by]?.playAttack();
      final shooterPos = _players[by]?.position ?? _mobs[by]?.position;
      final isLocalVictim = target == net.myId;
      victim?.hp = hp;
      victim?.flashHit();
      final impactAngle = shooterPos != null
          ? math.atan2(y - shooterPos.y, x - shooterPos.x)
          : 0.0;
      world.add(
        SparkSpatterFX(
          Vector2(x, y),
          impactAngle: impactAngle,
          blood: true,
          seed: dmg * 31 + hp,
        ),
      );
      world.add(
        FloatingDamageText(
          '$dmg',
          Vector2(x, y - 10),
          color: Palette.blood,
          textScale: isLocalVictim ? 1.2 : 1.0,
        ),
      );

      if (by == net.myId) {
        // My shot landed: hitmarker ping.
        stats.bumpHitMarker();
        Sfx.hitmarker();
      }
      if (isLocalVictim) {
        stats.hp.value = hp;
        addShake(0.45);
        Sfx.hurt();
        // Directional indicator pointing at the attacker.
        final me = _me;
        if (shooterPos != null && me != null) {
          stats.pushDamagePing(
            IsometricProjection.screenAngle(
              math.atan2(
                shooterPos.y - me.position.y,
                shooterPos.x - me.position.x,
              ),
            ),
          );
        }
      }
    };

    net.onKill = (target, by, targetName, byName) {
      final victim = _players[target];
      victim?.alive = false;
      final isMe = target == net.myId;
      final byMe = by == net.myId;
      // Wire names first: with AoI filtering the killer or victim may not
      // exist as a local component at all.
      final killerName = byName.isNotEmpty ? byName : _nameOf(by);
      final victimName = targetName.isNotEmpty ? targetName : _nameOf(target);
      stats.pushKill(KillFeedEntry(killerName, victimName, isMe || byMe));
      if (byMe && !isMe) {
        stats.streak.value++;
        stats.pushKillBanner(victimName, stats.streak.value);
        Sfx.kill();
      }
      if (isMe) {
        stats.alive.value = false;
        stats.respawnIn.value = GameConfig.respawnDelay;
        stats.streak.value = 0;
        _firing = false;
        Sfx.death();
      }
    };

    net.onRespawn = (id, x, y, hp) {
      final p = _players[id];
      if (p == null) return;
      p
        ..alive = true
        ..hp = hp
        ..teleport(x, y)
        ..protection = GameConfig.spawnProtection;
      if (id == net.myId) {
        camera.viewfinder.position = IsometricProjection.point(x, y);
        stats
          ..alive.value = true
          ..hp.value = hp
          ..respawnIn.value = 0;
        _ammo = GameConfig.magazine;
        _reloading = false;
        stats.ammo.value = _ammo;
        stats.reloading.value = false;
        Sfx.respawn();
      }
    };

    net.onXpGain = (gain, xp, level, xpNext, maxHp, attrPoints, leveledUp) {
      stats
        ..xp.value = xp
        ..level.value = level
        ..xpNext.value = xpNext
        ..maxHp.value = maxHp
        ..attrPoints.value = attrPoints;
      if (leveledUp) {
        stats.hp.value = maxHp;
      }
      final me = _me;
      if (me != null) {
        me.level = level;
        me.maxHp = maxHp;
        world.add(
          FloatingDamageText(
            '+$gain XP',
            Vector2(me.position.x, me.position.y - 46),
            color: const Color(0xFFFFC24D),
            textScale: 0.95,
          ),
        );
        if (leveledUp) {
          world.add(
            FloatingDamageText(
              'LEVEL $level!',
              Vector2(me.position.x, me.position.y - 66),
              color: const Color(0xFF9CE3FF),
              textScale: 1.5,
            ),
          );
        }
      }
      if (leveledUp) {
        stats.bumpLevelUp();
        if (attrPoints > 0) {
          stats.pushNotice(
            '$attrPoints ATTRIBUTE POINT${attrPoints == 1 ? '' : 'S'}'
            ' AVAILABLE — PRESS C',
          );
        }
        Sfx.respawn(); // brightest chime on the board — the level-up ding
      }
    };

    net.onPong = (ms) => stats.ping.value = ms;

    net.onLeave = (id) {
      _players.remove(id)?.removeFromParent();
      stats.playersOnline.value = _players.length;
    };

    net.onDisconnected = (err) {
      stats.connectionError.value = err?.toString();
      _scheduleReconnect();
    };
  }

  /// Try to get back into the arena with gentle backoff. The server assigns a
  /// fresh player id on success; the welcome handler resets local state.
  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    if (_reconnectAttempt >= 5) {
      stats.connection.value = 'closed';
      return;
    }
    stats.connection.value = 'reconnecting';
    const delays = [1, 2, 3, 5, 8];
    final delay = delays[_reconnectAttempt.clamp(0, delays.length - 1)];
    _reconnectAttempt++;
    _reconnectTimer = Timer(Duration(seconds: delay), () async {
      try {
        await net.connect(serverUrl, playerName, character: character);
      } catch (_) {
        _scheduleReconnect();
      }
    });
  }

  String _nameOf(String id) =>
      _players[id]?.name ?? _mobs[id]?.type.name ?? 'someone';

  PlayerComponent _spawnPlayer(PlayerState p, {required bool isLocal}) {
    final comp =
        PlayerComponent(
            id: p.id,
            isLocal: isLocal,
            name: isLocal ? playerName : p.name,
            colorIndex: p.color,
            position: Vector2(p.x, p.y),
            character: isLocal ? character : p.character,
          )
          ..aim = p.aim
          ..hp = p.hp
          ..maxHp = p.maxHp
          ..alive = p.alive
          ..kills = p.kills
          ..level = p.level;
    _players[p.id] = comp;
    world.add(comp);
    return comp;
  }

  // ---- Public input hooks (called from the Flutter widget layer) -----------

  void setMouseScreen(double x, double y) => _mouseScreen.setValues(x, y);
  void setFiring(bool v) => _firing = v;

  /// Weapon/impact feedback: rapid translational [MoveEffect.by] jolts on the
  /// camera viewfinder. [amount] (~0..1) scales the jolt size and duration.
  void addShake(double amount) {
    camera.shake(intensity: 14 * amount, duration: 0.09 + 0.14 * amount);
  }

  // ---- Keyboard ------------------------------------------------------------

  @override
  KeyEventResult onKeyEvent(
    KeyEvent event,
    Set<LogicalKeyboardKey> keysPressed,
  ) {
    _keys
      ..clear()
      ..addAll(keysPressed);
    if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.keyR) {
      _startReload();
    }
    if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.keyQ) {
      net.usePotion();
    }
    if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.keyE) {
      net.buyPotion();
    }
    if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.keyC) {
      stats.statsPanelOpen.value = !stats.statsPanelOpen.value;
      Sfx.ui();
    }
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape &&
        stats.statsPanelOpen.value) {
      stats.statsPanelOpen.value = false;
    }
    if (event is KeyDownEvent && stats.statsPanelOpen.value) {
      if (event.logicalKey == LogicalKeyboardKey.digit1) {
        net.spendAttr('dmg');
      } else if (event.logicalKey == LogicalKeyboardKey.digit2) {
        net.spendAttr('vit');
      } else if (event.logicalKey == LogicalKeyboardKey.digit3) {
        net.spendAttr('end');
      } else if (event.logicalKey == LogicalKeyboardKey.digit4) {
        net.spendAttr('agi');
      }
    }
    return KeyEventResult.handled;
  }

  // ---- Main loop -----------------------------------------------------------

  @override
  void update(double dt) {
    super.update(dt);
    _cooldown = math.max(0, _cooldown - dt);
    if (stats.potionCooldown.value > 0) {
      stats.potionCooldown.value = math.max(0, stats.potionCooldown.value - dt);
    }

    if (_reloading) {
      _reloadTimer -= dt;
      if (_reloadTimer <= 0) {
        _reloading = false;
        _ammo = GameConfig.magazine;
        stats.ammo.value = _ammo;
        stats.reloading.value = false;
      }
    }

    if (!stats.alive.value && stats.respawnIn.value > 0) {
      stats.respawnIn.value = math.max(0, stats.respawnIn.value - dt);
    }
    // RTT probe every couple of seconds.
    _pingTimer -= dt;
    if (_pingTimer <= 0 && net.connected) {
      net.sendPing();
      _pingTimer = 2;
    }

    final me = _me;
    if (me != null) {
      _updateAim(me);
      if (me.alive) {
        _updateMovement(me, dt);
        _updateFootsteps(me, dt);
        // The character sheet safeties the trigger: clicking its [+]
        // buttons must never double as pulling the trigger.
        if (_firing && !stats.statsPanelOpen.value) {
          _tryFire(me);
        }
      }
      _updateStamina(me, dt);
      _sendInput(me);
    }

    _updateCamera(dt);
  }

  /// Sprint fuel: drain while actually sprint-moving, refill otherwise. The
  /// empty-tank lockout only re-arms once the gauge climbs back over
  /// [GameConfig.sprintMinStamina].
  void _updateStamina(PlayerComponent me, double dt) {
    final max = stats.maxStamina.value;
    final sprinting = me.alive && me.moving && me.running;
    if (sprinting) {
      _stamina = math.max(0, _stamina - GameConfig.staminaDrainPerSec * dt);
      if (_stamina <= 0) _sprintLocked = true;
    } else if (_stamina < max) {
      _stamina = math.min(max, _stamina + GameConfig.staminaRegenPerSec * dt);
    }
    if (_sprintLocked && _stamina >= GameConfig.sprintMinStamina) {
      _sprintLocked = false;
    }
    stats.stamina.value = _stamina;
  }

  void _updateFootsteps(PlayerComponent me, double dt) {
    if (!me.moving) {
      _stepTimer = 0.08; // first step lands quickly when movement resumes
      return;
    }
    _stepTimer -= dt;
    if (_stepTimer <= 0) {
      Sfx.step(running: me.running);
      _stepTimer = me.running ? 0.24 : 0.34;
    }
  }

  void _updateAim(PlayerComponent me) {
    final wm = IsometricProjection.unproject(
      camera.globalToLocal(_mouseScreen),
    );
    _aim = math.atan2(wm.y - me.position.y, wm.x - me.position.x);
    me.aim = _aim;
  }

  void _updateMovement(PlayerComponent me, double dt) {
    var dx = 0.0, dy = 0.0;
    if (_down(LogicalKeyboardKey.keyW) || _down(LogicalKeyboardKey.arrowUp)) {
      dy -= 1;
    }
    if (_down(LogicalKeyboardKey.keyS) || _down(LogicalKeyboardKey.arrowDown)) {
      dy += 1;
    }
    if (_down(LogicalKeyboardKey.keyA) || _down(LogicalKeyboardKey.arrowLeft)) {
      dx -= 1;
    }
    if (_down(LogicalKeyboardKey.keyD) ||
        _down(LogicalKeyboardKey.arrowRight)) {
      dx += 1;
    }

    // Sprint needs fuel: an empty tank locks it out until the gauge climbs
    // back over the re-engage floor (see _updateStamina).
    final running =
        (_down(LogicalKeyboardKey.shiftLeft) ||
            _down(LogicalKeyboardKey.shiftRight)) &&
        !_sprintLocked &&
        _stamina > 0;
    me.running = running;

    if (dx == 0 && dy == 0) {
      me.moving = false;
      return;
    }
    me.moving = true;
    final len = math.sqrt(dx * dx + dy * dy);
    dx /= len;
    dy /= len;
    // AGI raises the base stride; the server scales its speed budget by the
    // same multiplier, so honest clients never trip the movement validator.
    final speed =
        GameConfig.moveSpeed *
        Progression.speedMultiplierFor(_attrs) *
        (running ? GameConfig.runMultiplier : 1);

    // The exact wall collision the server enforces (axis-separated slide +
    // world clamp, shared in net/sim.dart) against the current zone's map,
    // so prediction and authoritative result agree around cover.
    final next = movePlayer(
      me.position.x,
      me.position.y,
      me.position.x + dx * speed * dt,
      me.position.y + dy * speed * dt,
      map: _map,
    );
    me.position.setValues(next.x, next.y);
  }

  void _tryFire(PlayerComponent me) {
    if (_reloading || _cooldown > 0) return;
    if (_ammo <= 0) {
      Sfx.dryFire();
      _cooldown = 0.25; // rate-limit the dry click
      _startReload();
      return;
    }
    _cooldown = GameConfig.fireCooldown;
    _ammo--;
    stats.ammo.value = _ammo;

    final angle =
        _aim + (_rng.nextDouble() - 0.5) * GameConfig.bulletSpread * 2;
    // Shots originate in the flat ballistic plane the server simulates; the
    // visual lift is added back inside _spawnShotEffects.
    final origin = me.firePoint();
    me.kick();
    _spawnShotEffects(
      origin,
      angle,
      colorIndex: me.colorIndex,
      shooterId: me.id,
    );
    // Directional recoil punch reads as the gun pushing back into you.
    camera.punch(IsometricProjection.screenAngle(angle), amount: 2.6);
    Sfx.shot();
    final aimPoint = IsometricProjection.unproject(
      camera.globalToLocal(_mouseScreen),
    );
    net.sendFire(origin.x, origin.y, angle, aimX: aimPoint.x, aimY: aimPoint.y);

    if (_ammo <= 0) _startReload();
  }

  void _startReload() {
    if (_reloading || _ammo == GameConfig.magazine) return;
    _reloading = true;
    _reloadTimer = GameConfig.reloadTime;
    stats.reloading.value = true;
    Sfx.reload();
  }

  /// Muzzle flash + a tracer clipped by the same line-of-sight rules the
  /// server applies: nearest wall, then the first body (dummy, mob, or
  /// player) the ray crosses. [origin] is the in-plane ballistic origin —
  /// exactly what the server raycasts — and the drawn effects are lifted to
  /// gun height on top of it, so what you see is what the server resolves.
  void _spawnShotEffects(
    Vector2 origin,
    double angle, {
    int? colorIndex,
    String? shooterId,
  }) {
    final visual = IsometricProjection.lift(origin, PlayerComponent.muzzleLift);
    world.add(MuzzleFlashFX(visual.clone(), angle));

    final dirX = math.cos(angle), dirY = math.sin(angle);
    var dist = wallDistance(origin.x, origin.y, angle, map: _map);

    // Practice dummies stand in front of the walls: the nearest live one the
    // ray crosses soaks the shot. Resolved per client (they are cosmetic
    // props), so remote tracers hit them too.
    TargetDummy? struck;
    for (final dummy in _dummies) {
      if (!dummy.alive) continue;
      final t = rayCircle(
        origin.x,
        origin.y,
        dirX,
        dirY,
        dummy.position.x,
        dummy.position.y,
        TargetDummy.radius,
      );
      if (t != null && t < dist) {
        dist = t;
        struck = dummy;
      }
    }

    // Mobs and players clip the tracer too, but their impact FX and damage
    // arrive with the server's authoritative hit/mobHit — no local spark,
    // no double burst, and no tracer flying through a body the server says
    // the bullet stopped in.
    var bodyStruck = false;
    for (final mob in _mobs.values) {
      if (!mob.alive) continue;
      // Same standing-billboard box the server raycasts (see
      // rayMobBillboard), so the tracer stops exactly where damage lands.
      final t = rayMobBillboard(
        origin.x,
        origin.y,
        dirX,
        dirY,
        mob.position.x,
        mob.position.y,
        mob.type,
      );
      if (t != null && t < dist) {
        dist = t;
        struck = null;
        bodyStruck = true;
      }
    }
    for (final p in _players.values) {
      // Spawn-protected players don't soak bullets on the server either.
      if (p.id == shooterId || !p.alive || p.protection > 0) continue;
      final t = rayCircle(
        origin.x,
        origin.y,
        dirX,
        dirY,
        p.position.x,
        p.position.y,
        GameConfig.playerRadius,
      );
      if (t != null && t < dist) {
        dist = t;
        struck = null;
        bodyStruck = true;
      }
    }

    world.add(
      BulletTracerFX.ray(
        origin: visual,
        angle: angle,
        distance: dist,
        color: Palette.tracer,
      ),
    );
    // Spark + damage where the tracer meets something within range.
    if (dist < GameConfig.bulletRange && !bodyStruck) {
      final hit = visual + Vector2(dirX, dirY) * dist;
      world.add(
        SparkSpatterFX(
          hit,
          impactAngle: angle,
          blood: false,
          seed: hit.x.toInt(),
        ),
      );
      struck?.takeDamage(GameConfig.bulletDamage.round(), impact: hit);
    }
  }

  void _sendInput(PlayerComponent me) {
    net.sendInput(
      x: me.position.x,
      y: me.position.y,
      aim: me.aim,
      moving: me.moving,
      running: me.running,
    );
  }

  void _updateCamera(double dt) {
    final me = _me;
    final vp = camera.viewport.size;
    final halfW = vp.x / (2 * _zoom);
    final halfH = vp.y / (2 * _zoom);

    final focus = IsometricProjection.project(
      me?.position ?? Vector2(_map.w / 2, _map.h / 2),
    );
    final minX = -_map.h * IsometricProjection.horizontal;
    final maxX = _map.w * IsometricProjection.horizontal;
    final minY = 0.0;
    final maxY = (_map.w + _map.h) * IsometricProjection.vertical;
    final tx = maxX - minX > halfW * 2
        ? focus.x.clamp(minX + halfW, maxX - halfW)
        : (minX + maxX) / 2;
    final ty = maxY - minY > halfH * 2
        ? focus.y.clamp(minY + halfH, maxY - halfH)
        : (minY + maxY) / 2;

    // Ease the viewfinder itself toward the target rather than writing an
    // absolute position every frame, so the shake effects mounted on it can
    // land their jolts on top without being overwritten.
    final k = (dt * 10).clamp(0.0, 1.0);
    final cur = camera.viewfinder.position;
    camera.viewfinder.position = Vector2(
      cur.x + (tx - cur.x) * k,
      cur.y + (ty - cur.y) * k,
    );
  }

  bool _down(LogicalKeyboardKey k) => _keys.contains(k);
}
