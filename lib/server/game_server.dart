/// Authoritative real-time game server for Gun Arena.
///
/// Kept in `lib/` (rather than `bin/`) so it can be imported by the thin
/// `bin/server.dart` launcher AND by smoke tests that drive it in-process.
/// Only imported by server/test code — never by the Flutter app — so its
/// `dart:io` dependency never reaches a web/desktop client build.
///
/// Movement is client-predicted (low latency, good feel) but validated here:
/// each input may travel at most its speed budget, through the same wall
/// collision the client runs (shared in `net/sim.dart`). Anything that
/// affects other players — hits, damage, kills — is decided here so no
/// client can cheat its way to a kill.
///
/// The world is a set of [Zone]s (see `net/zones.dart`), each with its own
/// map, mobs, and portals. Clients only ever receive entities in their zone
/// within [GameConfig.aoiRadius] of them (area of interest). Progression
/// (XP -> level) is granted here and persisted per player name via
/// [PlayerStore], so it survives reconnects and server restarts.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import '../net/protocol.dart';
import '../net/sim.dart';
import '../net/zones.dart';

int _nextId = 1;
final math.Random _rng = math.Random();

/// Persistent, name-keyed progression record. XP is the source of truth;
/// level is always derived. Kills/deaths here are lifetime totals; the
/// connected [PlayerState] counters last for the whole continuous session.
class PlayerProfile {
  PlayerProfile({
    this.xp = 0,
    this.kills = 0,
    this.deaths = 0,
    this.gold = 0,
    this.potions = GameConfig.startingPotions,
    String? zone,
    Attrs? attrs,
  }) : zone = zone ?? ZoneMap.defaultZoneId,
       attrs = attrs ?? Attrs();

  int xp;
  int kills;
  int deaths;
  int gold;
  int potions;
  String zone; // last zone; reconnects and respawns land here

  /// Spent attribute allocations; unspent is derived from level (see
  /// [unspent]), so pre-attribute profiles pick up their back pay on load.
  final Attrs attrs;

  int get level => Progression.levelForXp(xp);

  int get unspent => Progression.unspentPoints(level, attrs);

  Map<String, dynamic> toJson() => {
    'xp': xp,
    'k': kills,
    'd': deaths,
    'g': gold,
    'p': potions,
    'z': zone,
    'at': attrs.toJson(),
  };

  factory PlayerProfile.fromJson(Map<String, dynamic> j) => PlayerProfile(
    xp: (j['xp'] as num?)?.toInt() ?? 0,
    kills: (j['k'] as num?)?.toInt() ?? 0,
    deaths: (j['d'] as num?)?.toInt() ?? 0,
    gold: (j['g'] as num?)?.toInt() ?? 0,
    potions: (j['p'] as num?)?.toInt() ?? GameConfig.startingPotions,
    zone: j['z'] as String?,
    attrs: Attrs.fromJson(j['at'] as Map<String, dynamic>?),
  );
}

/// Loads/saves every [PlayerProfile] as one JSON file. Identity is the
/// trimmed, lowercased player name — no accounts or passwords yet, so two
/// players joining under the same name share a profile (prototype rule).
/// A null [path] keeps everything in memory (tests, throwaway servers).
class PlayerStore {
  PlayerStore(this.path) {
    _load();
  }

  final String? path;
  final Map<String, PlayerProfile> _byName = {};
  bool _dirty = false;

  static String _key(String name) => name.trim().toLowerCase();

  PlayerProfile profileFor(String name) =>
      _byName.putIfAbsent(_key(name), PlayerProfile.new);

  void markDirty() => _dirty = true;

  void _load() {
    final p = path;
    if (p == null) return;
    try {
      final f = File(p);
      if (!f.existsSync()) return;
      final j = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      ((j['players'] as Map<String, dynamic>?) ?? {}).forEach((name, v) {
        _byName[name] = PlayerProfile.fromJson(v as Map<String, dynamic>);
      });
    } catch (e) {
      stderr.writeln('⚠️  could not load player store $p: $e');
    }
  }

  /// Write to disk when something changed (or [force] on shutdown).
  void flush({bool force = false}) {
    final p = path;
    if (p == null || (!_dirty && !force)) return;
    _dirty = false;
    try {
      File(p).writeAsStringSync(
        jsonEncode({
          // v3: profiles carry attribute allocations ('at').
          'version': 3,
          'players': _byName.map((k, v) => MapEntry(k, v.toJson())),
        }),
      );
    } catch (e) {
      stderr.writeln('⚠️  could not save player store $p: $e');
    }
  }
}

/// One connected player.
class Client {
  Client(this.socket, this.state);
  final WebSocket socket;
  final PlayerState state;

  /// Set once the join message names the player; no gameplay before that.
  bool joined = false;
  PlayerProfile? profile;
  String zoneId = ZoneMap.defaultZoneId;

  double respawnAt = 0; // world-clock seconds; 0 = not waiting
  double protectedUntil = 0; // spawn protection deadline (world-clock)
  double portalLockUntil = 0; // brief cooldown after a zone transfer
  double potionReadyAt = 0; // world-clock gate for the next consumable

  // Movement validation: a travel allowance that refills with time (token
  // bucket), so jitter-batched inputs still fit but sustained movement can
  // never beat the real max speed.
  double moveBudget = 0;
  double lastInputAt = 0; // world-clock time of the last processed input
}

/// One live AI mob plus its behaviour scratch state.
class ServerMob {
  ServerMob(this.state);
  final MobState state;
  double attackReadyAt = 0; // world-clock gate for the next claw swipe
  double rethinkAt = 0; // when to re-roll the wander direction
  double wanderAngle = 0;
}

/// Runtime state for one zone: the static map plus its live mob population.
class Zone {
  Zone(this.map);
  final ZoneMap map;
  final Map<String, ServerMob> mobs = {};
  double nextMobSpawnAt = 0;

  /// Regular-mob population this zone holds, rolled between
  /// [GameServer.minMobs] and [GameServer.maxMobs] at server startup. The boss
  /// doesn't count against it.
  int mobTarget = 0;

  /// False while the wave is pouring in on the burst cadence; true once the
  /// target is reached, so later single deaths refill at the slower pace.
  bool waveFilled = false;

  /// When the zone's boss (next) rises; pushed out each time one falls.
  double nextBossAt = double.infinity;
}

class GameServer {
  /// Mob rules default to [GameConfig] but can be overridden so tests can
  /// fill the mob cap in seconds.
  /// [savePath] is the player-store JSON file; null keeps progression
  /// in-memory only (used by most tests).
  GameServer({
    this.minMobs = GameConfig.minMobs,
    this.maxMobs = GameConfig.maxMobs,
    this.bonusDrones = GameConfig.bonusDrones,
    this.mobSpawnInterval = GameConfig.mobSpawnInterval,
    this.bossFirstSpawnSeconds = GameConfig.bossFirstSpawn,
    this.bossRespawnSeconds = GameConfig.bossRespawn,
    String? savePath,
  }) : _store = PlayerStore(savePath) {
    for (final map in ZoneMap.registry.values) {
      _zones[map.id] = Zone(map)..mobTarget = _rollMobTarget();
    }
  }

  final int minMobs; // per zone, lower bound of the rolled population
  final int maxMobs; // per zone, upper bound (0 disables mobs and the boss)
  final int bonusDrones; // per zone, always-Drone extras on top of the target
  final double mobSpawnInterval;
  final double bossFirstSpawnSeconds;
  final double bossRespawnSeconds;

  final PlayerStore _store;
  final Map<String, Zone> _zones = {};
  final Map<String, Client> _clients = {};
  int _nextMobId = 1;
  double _clock = 0; // seconds since start
  double _nextStoreFlushAt = 0;
  HttpServer? _http;
  Timer? _tickTimer;

  /// The port the server actually bound to (useful when binding to port 0).
  int get port => _http?.port ?? 0;

  Zone _zoneOf(Client c) => _zones[c.zoneId] ?? _zones.values.first;

  /// The one true health pool: level growth plus VIT allocation. Every heal,
  /// respawn, and full-health check goes through this rather than the
  /// level-only baseline, or VIT points would silently stop mattering there.
  int _maxHpOf(Client c) =>
      Progression.maxHpFor(c.state.level, c.profile?.attrs ?? Attrs());

  Iterable<Client> _zoneClients(String zoneId) =>
      _clients.values.where((c) => c.zoneId == zoneId);

  Future<void> start(int port, {bool log = true}) async {
    _http = await HttpServer.bind(InternetAddress.anyIPv4, port);
    if (log) {
      stdout.writeln(
        '🎮 Gun Arena server listening on ws://localhost:${_http!.port}',
      );
      stdout.writeln(
        '   zones: '
        '${_zones.values.map((z) => '${z.map.id} ${z.map.w.toInt()}x${z.map.h.toInt()}').join(', ')}'
        ' | tick ${GameConfig.tickRateHz}Hz',
      );
    }

    // First mob arrives quickly, the wave bursts in behind it, and the boss
    // clock starts ticking.
    for (final z in _zones.values) {
      z.nextMobSpawnAt = _clock + math.min(2.0, mobSpawnInterval);
      z.nextBossAt = _clock + bossFirstSpawnSeconds;
    }

    final tickMs = (1000 / GameConfig.tickRateHz).round();
    _tickTimer = Timer.periodic(
      Duration(milliseconds: tickMs),
      (_) => _tick(tickMs / 1000),
    );

    _http!.listen((req) async {
      if (WebSocketTransformer.isUpgradeRequest(req)) {
        try {
          final ws = await WebSocketTransformer.upgrade(req);
          _onConnect(ws);
        } catch (_) {
          /* ignore bad upgrades */
        }
      } else {
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.text
          ..write('Gun Arena server up. Connect a game client via WebSocket.');
        await req.response.close();
      }
    });
  }

  Future<void> stop() async {
    _tickTimer?.cancel();
    for (final c in _clients.values) {
      await c.socket.close();
    }
    _clients.clear();
    _store.flush(force: true);
    await _http?.close(force: true);
  }

  void _onConnect(WebSocket ws) {
    // The player doesn't enter the world until the join message names them —
    // the name keys the persistent profile that decides their zone and level.
    final client = Client(
      ws,
      PlayerState(
        id: 'p${_nextId++}',
        name: 'Recruit',
        x: 0,
        y: 0,
        color: _rng.nextInt(6),
      ),
    );
    ws.listen(
      (data) => _onMessage(client, data),
      onDone: () => _onDisconnect(client),
      onError: (_) => _onDisconnect(client),
      cancelOnError: true,
    );
  }

  void _join(Client client, String? rawName, {String? character}) {
    if (client.joined) return;
    final n = rawName?.trim();
    final s = client.state;
    if (n != null && n.isNotEmpty) {
      s.name = n.substring(0, math.min(16, n.length));
    }
    // The chosen skin rides every snapshot so other clients render it;
    // unknown values fall back rather than trusting the wire.
    s.character = Characters.sanitize(character);

    final profile = _store.profileFor(s.name);
    client.profile = profile;
    client.zoneId = _zones.containsKey(profile.zone)
        ? profile.zone
        : ZoneMap.defaultZoneId;
    s.level = profile.level;
    s.maxHp = _maxHpOf(client);
    s.hp = s.maxHp;

    final zone = _zoneOf(client);
    final spawn = _spawnPoint(zone);
    s
      ..x = spawn.$1
      ..y = spawn.$2;
    client.protectedUntil = _clock + GameConfig.spawnProtection;
    client.lastInputAt = _clock;
    client.joined = true;
    _clients[s.id] = client;
    stdout.writeln(
      '+ ${s.id} "${s.name}" joined ${zone.map.id} '
      'lv${s.level} (${_clients.length} online)',
    );

    _send(client, {
      't': MsgType.welcome,
      'id': s.id,
      'zone': zone.map.id,
      'map': zone.map.toJson(),
      'world': {'w': zone.map.w, 'h': zone.map.h},
      'spawn': {'x': spawn.$1, 'y': spawn.$2},
      'xp': profile.xp,
      'lv': profile.level,
      'nx': Progression.xpForLevel(profile.level + 1),
      'gold': profile.gold,
      'pc': profile.potions,
      'mh': s.maxHp,
      'at': profile.attrs.toJson(),
      'ap': profile.unspent,
      'players': _zoneClients(
        zone.map.id,
      ).map((c) => c.state.toJson()).toList(),
    });
  }

  void _onMessage(Client client, dynamic data) {
    if (data is! String) return;
    Map<String, dynamic> m;
    try {
      m = decodeMsg(data);
    } catch (_) {
      return;
    }
    if (!client.joined) {
      // Nothing counts before the handshake names the player.
      if (m['t'] == MsgType.join) {
        _join(client, m['n'] as String?, character: m['ch'] as String?);
      }
      return;
    }
    final s = client.state;
    switch (m['t']) {
      case MsgType.input:
        if (!s.alive) break;
        s.aim = (m['a'] as num).toDouble();
        s.moving = (m['m'] ?? 0) == 1;
        s.running = (m['r'] ?? 0) == 1;
        _applyMovement(
          client,
          (m['x'] as num).toDouble(),
          (m['y'] as num).toDouble(),
        );
        break;
      case MsgType.fire:
        if (!s.alive) break;
        // Opening fire forfeits any remaining spawn protection.
        client.protectedUntil = 0;
        _resolveFire(
          client,
          (m['x'] as num).toDouble(),
          (m['y'] as num).toDouble(),
          (m['a'] as num).toDouble(),
          aimX: (m['tx'] as num?)?.toDouble(),
          aimY: (m['ty'] as num?)?.toDouble(),
        );
        break;
      case MsgType.usePotion:
        _usePotion(client);
        break;
      case MsgType.buyPotion:
        _buyPotion(client);
        break;
      case MsgType.spendAttr:
        _spendAttr(client, m['k'] as String?);
        break;
      case MsgType.ping:
        _send(client, {'t': MsgType.pong, 'ts': m['ts']});
        break;
    }
  }

  /// The client *proposes* a position; the server grants at most the speed
  /// budget accrued since its last input and walks the player there through
  /// the shared wall collision ([movePlayer]). Honest clients run the same
  /// collision, so they sail through untouched; hacked ones can neither
  /// speed, teleport, nor clip through cover.
  void _applyMovement(Client client, double reqX, double reqY) {
    final s = client.state;
    final map = _zoneOf(client).map;
    // AGI legitimately raises a player's top speed, so their travel budget
    // scales with it — an unspent-AGI client keeps the tight baseline.
    final agiScale = Progression.speedMultiplierFor(
      client.profile?.attrs ?? Attrs(),
    );
    client.moveBudget = math.min(
      moveBudgetCap * agiScale,
      client.moveBudget +
          (_clock - client.lastInputAt) * moveBudgetRate * agiScale,
    );
    client.lastInputAt = _clock;

    final dx =
        _clamp(reqX, GameConfig.playerRadius, map.w - GameConfig.playerRadius) -
        s.x;
    final dy =
        _clamp(reqY, GameConfig.playerRadius, map.h - GameConfig.playerRadius) -
        s.y;
    final dist = math.sqrt(dx * dx + dy * dy);
    if (dist < 1e-9) return;
    // Wildly far requests are stale (sent before a respawn or zone teleport
    // landed) or spoofed: hold position and let the client reconcile to us.
    if (dist > moveRejectDistance) return;

    final f = math.min(dist, client.moveBudget) / dist;
    client.moveBudget -= dist * f;
    final r = movePlayer(s.x, s.y, s.x + dx * f, s.y + dy * f, map: map);
    s.x = r.x;
    s.y = r.y;
  }

  /// Test-only hook: forcibly place a player. In-process integration tests
  /// need deterministic positions, and the network path deliberately can't
  /// teleport anymore.
  void placePlayerForTest(String id, double x, double y) {
    final c = _clients[id];
    if (c == null) return;
    c.state
      ..x = x
      ..y = y;
    c.moveBudget = 0;
    c.lastInputAt = _clock;
  }

  /// Test-only hook: drop a mob of [type] at an exact spot (bypasses the
  /// spawn cap and cadence). Returns its id.
  String spawnMobForTest(
    int type,
    double x,
    double y, {
    String zoneId = ZoneMap.defaultZoneId,
    int level = 1,
  }) {
    final id = 'm${_nextMobId++}';
    _zones[zoneId]!.mobs[id] = ServerMob(
      MobState(id: id, type: type, level: level, x: x, y: y),
    );
    return id;
  }

  /// Test-only hook: current mob population of a zone (AoI hides distant
  /// mobs from client snapshots, so tests can't count them over the wire).
  int mobCountForTest(String zoneId) => _zones[zoneId]?.mobs.length ?? 0;

  /// Test-only hook: the live mob states in a zone (same AoI caveat as
  /// [mobCountForTest]) — lets tests assert types, levels, and boss stats.
  List<MobState> mobsForTest(String zoneId) => [
    for (final m in _zones[zoneId]?.mobs.values ?? <ServerMob>[]) m.state,
  ];

  /// Test-only hook: run the real XP pipeline (level derivation, heal,
  /// xpGain message, persistence) without grinding mobs in real time.
  void grantXpForTest(String id, int amount) {
    final c = _clients[id];
    if (c != null) _grantXp(c, amount);
  }

  /// Test-only hook: run the persistent loot pipeline without relying on a
  /// random potion roll.
  void grantLootForTest(String id, {int gold = 0, int potions = 0}) {
    final c = _clients[id];
    if (c != null) _grantLoot(c, gold: gold, potions: potions);
  }

  /// Test-only hook: lower HP without involving another actor.
  void damagePlayerForTest(String id, int amount) {
    final c = _clients[id];
    if (c != null && c.state.alive && amount > 0) {
      c.state.hp = math.max(1, c.state.hp - amount);
    }
  }

  /// Server-side hitscan. Casts a ray from the shooter and finds the nearest
  /// living target along it — in the shooter's zone only — but only if no
  /// wall blocks the shot first.
  void _resolveFire(
    Client shooter,
    double ox,
    double oy,
    double angle, {
    double? aimX,
    double? aimY,
  }) {
    // The muzzle the client claims must sit close to the player the server
    // knows about, with a clear line from body to muzzle — otherwise the
    // shot is fired from the body itself (no shooting from around corners
    // or across the map).
    final zone = _zoneOf(shooter);
    final map = zone.map;
    final ps = shooter.state;
    final odx = ox - ps.x, ody = oy - ps.y;
    final od = math.sqrt(odx * odx + ody * ody);
    if (od > maxMuzzleOffset ||
        (od > 1e-6 &&
            wallDistance(
                  ps.x,
                  ps.y,
                  math.atan2(ody, odx),
                  maxDist: od,
                  map: map,
                ) <
                od)) {
      ox = ps.x;
      oy = ps.y;
    }

    _broadcastZone(
      zone.map.id,
      {
        't': MsgType.fire,
        'id': ps.id,
        'x': PlayerState.q(ox),
        'y': PlayerState.q(oy),
        'a': PlayerState.q(angle),
      },
      x: ox,
      y: oy,
    );

    final dx = math.cos(angle);
    final dy = math.sin(angle);
    final maxDist = wallDistance(ox, oy, angle, map: map);

    Client? best;
    double bestT = double.infinity;
    for (final c in _zoneClients(zone.map.id)) {
      if (identical(c, shooter) || !c.state.alive) continue;
      if (_clock < c.protectedUntil) continue; // spawn protection
      final fx = c.state.x - ox;
      final fy = c.state.y - oy;
      final proj = fx * dx + fy * dy;
      if (proj < 0 || proj > maxDist) continue;
      final cx = ox + dx * proj;
      final cy = oy + dy * proj;
      final d2 =
          (c.state.x - cx) * (c.state.x - cx) +
          (c.state.y - cy) * (c.state.y - cy);
      if (d2 <= GameConfig.playerRadius * GameConfig.playerRadius &&
          proj < bestT) {
        bestT = proj;
        best = c;
      }
    }

    // Mobs soak bullets too; the shot stops at whichever body it crosses
    // first, player or mob. Unlike players, a mob is hit-tested against its
    // full standing billboard — ground footprint to crown — so a shot that
    // visually crosses the sprite lands from any approach angle, and the
    // crosshair height on that billboard zones the damage (see _hitMob).
    ServerMob? bestMob;
    double bestMobT = double.infinity;
    for (final m in zone.mobs.values) {
      final s = m.state;
      final t = rayMobBillboard(ox, oy, dx, dy, s.x, s.y, s.kind);
      if (t != null && t <= maxDist && t < bestMobT) {
        bestMobT = t;
        bestMob = m;
      }
    }
    if (bestMob != null && bestMobT < bestT) {
      _hitMob(
        shooter,
        zone,
        bestMob,
        bestMobT,
        ox,
        oy,
        dx,
        dy,
        aimX: aimX,
        aimY: aimY,
      );
      return;
    }

    if (best == null) return;

    final victim = best.state;
    final falloff = 1.0 - 0.35 * (bestT / GameConfig.bulletRange);
    final dmg = Progression.bulletDamageFor(
      ps.level,
      shooter.profile?.attrs ?? Attrs(),
      falloff: falloff,
    );
    victim.hp = math.max(0, victim.hp - dmg);

    final hx = ox + dx * bestT;
    final hy = oy + dy * bestT;
    _broadcastZone(
      zone.map.id,
      {
        't': MsgType.hit,
        'target': victim.id,
        'by': ps.id,
        'dmg': dmg,
        'hp': victim.hp,
        'x': PlayerState.q(hx),
        'y': PlayerState.q(hy),
      },
      x: hx,
      y: hy,
    );

    if (victim.hp <= 0) {
      _killPlayer(best, byId: ps.id, byName: ps.name);
      shooter.state.kills++;
      shooter.profile?.kills++;
      _grantXp(shooter, GameConfig.xpPlayerKill);
      _grantLoot(shooter, gold: GameConfig.goldPlayerKill);
    }
  }

  /// Shared death bookkeeping for bullet and claw kills: session + lifetime
  /// counters, respawn scheduling, and the zone-wide kill message (with
  /// names, so kill feeds render even for entities outside a client's AoI).
  void _killPlayer(
    Client victim, {
    required String byId,
    required String byName,
  }) {
    final v = victim.state;
    v.alive = false;
    v.deaths++;
    victim.profile?.deaths++;
    _store.markDirty();
    victim.respawnAt = _clock + GameConfig.respawnDelay;
    _broadcastZone(victim.zoneId, {
      't': MsgType.kill,
      'target': v.id,
      'by': byId,
      'tn': v.name,
      'bn': byName,
    });
  }

  /// A bullet landed on [mob]: same falloff rules as player hits, scaled by
  /// where on the body it landed. The shooter's crosshair height on the
  /// mob's billboard picks the zone — head deals double, legs/feet half
  /// (see [MobType.hitZoneFor]). Destroyed mobs leave the sim immediately
  /// (and pay out XP); clients animate the wreck locally.
  void _hitMob(
    Client shooter,
    Zone zone,
    ServerMob mob,
    double t,
    double ox,
    double oy,
    double dx,
    double dy, {
    double? aimX,
    double? aimY,
  }) {
    final s = mob.state;
    // The claimed crosshair only counts if it actually sits on the shot
    // line (within spread plus a little quantization slack) — anything
    // else, or a fire message without one, deals plain body damage.
    var hitZone = HitZone.body;
    if (aimX != null && aimY != null) {
      final fx = aimX - ox, fy = aimY - oy;
      final along = fx * dx + fy * dy;
      final perp = (fx * dy - fy * dx).abs();
      if (along > 0 && perp <= 12 + along * GameConfig.bulletSpread * 2) {
        hitZone = s.kind.hitZoneFor(s.x, s.y, aimX, aimY);
      }
    }
    final falloff = 1.0 - 0.35 * (t / GameConfig.bulletRange);
    final dmg = Progression.bulletDamageFor(
      shooter.state.level,
      shooter.profile?.attrs ?? Attrs(),
      falloff: falloff,
      zoneMultiplier: hitZone.damageMultiplier,
    );
    s.hp = math.max(0, s.hp - dmg);
    final hx = ox + dx * t;
    final hy = oy + dy * t;
    _broadcastZone(
      zone.map.id,
      {
        't': MsgType.mobHit,
        'id': s.id,
        'by': shooter.state.id,
        'dmg': dmg,
        'hp': s.hp,
        'z': hitZone.code,
        'x': PlayerState.q(hx),
        'y': PlayerState.q(hy),
      },
      x: hx,
      y: hy,
    );
    if (s.hp <= 0) {
      s.alive = false;
      zone.mobs.remove(s.id);
      _broadcastZone(zone.map.id, {
        't': MsgType.mobKill,
        'id': s.id,
        'by': shooter.state.id,
      });
      _grantXp(shooter, s.kind.xpAt(s.level));
      final potionDrop = s.kind.boss
          ? GameConfig.bossPotionDrop
          : (_rng.nextDouble() < GameConfig.potionDropChance ? 1 : 0);
      _grantLoot(
        shooter,
        gold: s.kind.goldAt(s.level),
        potions: potionDrop,
        x: s.x,
        y: s.y,
      );
      if (s.kind.boss) {
        zone.nextBossAt = _clock + bossRespawnSeconds;
        stdout.writeln(
          '👑 boss down in ${zone.map.id} by '
          '${shooter.state.name} — next in ${bossRespawnSeconds.round()}s',
        );
      }
    }
  }

  /// Award XP, derive the level, and tell the earner. Leveling up refills
  /// health on the spot — the classic MMO ding — and banks fresh attribute
  /// points ('ap' rides the message so the HUD can prompt to spend them).
  void _grantXp(Client client, int amount) {
    final profile = client.profile;
    if (profile == null || amount <= 0) return;
    final before = profile.level;
    profile.xp += amount;
    final after = profile.level;
    client.state.level = after;
    client.state.maxHp = _maxHpOf(client);
    final leveled = after > before;
    if (leveled && client.state.alive) {
      client.state.hp = client.state.maxHp;
    }
    _store.markDirty();
    _send(client, {
      't': MsgType.xpGain,
      'g': amount,
      'xp': profile.xp,
      'lv': after,
      'nx': Progression.xpForLevel(after + 1),
      'mh': client.state.maxHp,
      'ap': profile.unspent,
      'lu': leveled ? 1 : 0,
    });
    if (leveled) {
      stdout.writeln('⭐ ${client.state.name} reached level $after');
    }
  }

  /// Allocate one attribute point, fully validated here: the client only
  /// ever proposes; allocations and their derived stats are server truth.
  /// Every outcome answers with the current allocation state so a stale or
  /// spammy client self-corrects.
  void _spendAttr(Client client, String? key) {
    final profile = client.profile;
    final s = client.state;
    if (profile == null) return;
    String? reason;
    if (key == null || !Attrs.keys.contains(key)) {
      reason = 'Unknown attribute.';
    } else if (profile.unspent <= 0) {
      reason = 'No attribute points to spend.';
    } else if (profile.attrs[key] >= GameConfig.attrCap) {
      reason = 'That attribute is at its cap.';
    }
    if (reason == null) {
      profile.attrs.add(key!);
      _store.markDirty();
      s.maxHp = _maxHpOf(client);
      if (key == 'vit' && s.alive) {
        // The new headroom arrives filled so the point feels immediate;
        // an existing wound stays a wound.
        s.hp = math.min(s.maxHp, s.hp + GameConfig.hpPerVit);
      }
      stdout.writeln(
        '📈 ${s.name} +1 $key '
        '(${Attrs.keys.map((k) => '$k ${profile.attrs[k]}').join(', ')}, '
        '${profile.unspent} left)',
      );
    }
    _send(client, {
      't': MsgType.attrs,
      'ok': reason == null ? 1 : 0,
      'why': ?reason,
      'at': profile.attrs.toJson(),
      'ap': profile.unspent,
      'mh': s.maxHp,
      'hp': s.hp,
    });
  }

  /// Add persistent rewards and send one compact loot notification. A drop
  /// position (the fallen mob) rides along so the client can mark the spot.
  void _grantLoot(
    Client client, {
    int gold = 0,
    int potions = 0,
    double? x,
    double? y,
  }) {
    final profile = client.profile;
    if (profile == null || (gold <= 0 && potions <= 0)) return;
    profile.gold += math.max(0, gold);
    profile.potions += math.max(0, potions);
    _store.markDirty();
    _send(client, {
      't': MsgType.loot,
      'gg': math.max(0, gold),
      'gold': profile.gold,
      'pg': math.max(0, potions),
      'pc': profile.potions,
      if (x != null) 'x': PlayerState.q(x),
      if (y != null) 'y': PlayerState.q(y),
    });
  }

  /// Consume and heal entirely on the authoritative server. Every outcome
  /// returns current state so a reconnecting or impatient client self-heals.
  void _usePotion(Client client) {
    final profile = client.profile;
    final s = client.state;
    if (profile == null) return;
    final maxHp = _maxHpOf(client);
    String? reason;
    if (!s.alive) {
      reason = 'You cannot use a potion while down.';
    } else if (s.hp >= maxHp) {
      reason = 'Health is already full.';
    } else if (profile.potions <= 0) {
      reason = 'No health potions remaining.';
    } else if (_clock < client.potionReadyAt) {
      reason = 'Potion is cooling down.';
    }

    var healed = 0;
    if (reason == null) {
      final before = s.hp;
      s.hp = math.min(
        maxHp,
        s.hp + Progression.potionHealingFor(s.level, profile.attrs),
      );
      healed = s.hp - before;
      profile.potions--;
      client.potionReadyAt = _clock + GameConfig.potionCooldown;
      _store.markDirty();
    }
    _send(client, {
      't': MsgType.potion,
      'ok': reason == null ? 1 : 0,
      'why': ?reason,
      'heal': healed,
      'hp': s.hp,
      'mh': maxHp,
      'pc': profile.potions,
      'gold': profile.gold,
      'cd': math.max(0, client.potionReadyAt - _clock),
    });
  }

  /// The first vendor loop: sanctuary quartermasters exchange earned gold
  /// for potions. Location and balance are validated here, never by the HUD.
  void _buyPotion(Client client) {
    final profile = client.profile;
    if (profile == null) return;
    String? reason;
    if (!client.state.alive) {
      reason = 'You cannot trade while down.';
    } else if (!_inMobSafeZone(_zoneOf(client), client)) {
      reason = 'Potion vendors only operate inside safe zones.';
    } else if (profile.gold < GameConfig.potionGoldCost) {
      reason = 'You need ${GameConfig.potionGoldCost} gold for a potion.';
    }
    if (reason == null) {
      profile.gold -= GameConfig.potionGoldCost;
      profile.potions++;
      _store.markDirty();
    }
    _send(client, {
      't': MsgType.purchase,
      'ok': reason == null ? 1 : 0,
      'why': ?reason,
      'gold': profile.gold,
      'pc': profile.potions,
    });
  }

  // ---- Zones ---------------------------------------------------------------

  /// Walk-on portal transfer: move the player to the destination zone and
  /// hand them the new map. The old zone's clients see them vanish from
  /// snapshots; the new zone's clients pick them up the same way.
  void _transferZone(Client client, Portal portal) {
    if (client.state.level < portal.requiredLevel) {
      client.portalLockUntil = _clock + 1.5;
      _send(client, {
        't': MsgType.notice,
        'ok': 0,
        'text': 'Reach level ${portal.requiredLevel} to enter ${portal.label}.',
      });
      return;
    }
    final dest = _zones[portal.toZone];
    if (dest == null) return;
    final s = client.state;
    client.zoneId = dest.map.id;
    client.profile?.zone = dest.map.id;
    _store.markDirty();
    s
      ..x = portal.toX
      ..y = portal.toY;
    client.moveBudget = 0;
    client.lastInputAt = _clock;
    client.protectedUntil = _clock + GameConfig.spawnProtection;
    client.portalLockUntil = _clock + 1.5;
    stdout.writeln('🌀 ${s.name} -> ${dest.map.id}');
    _send(client, {
      't': MsgType.zoneChange,
      'zone': dest.map.id,
      'map': dest.map.toJson(),
      'x': s.x,
      'y': s.y,
      'players': _zoneClients(
        dest.map.id,
      ).map((c) => c.state.toJson()).toList(),
    });
  }

  // ---- Mobs --------------------------------------------------------------

  /// Runs every tick: holds each persistent zone at its rolled mob target,
  /// raises the boss, and steps each mob's brain.
  void _updateMobs(Zone zone, double dt) {
    // Regular population (the rolled target plus the bonus-Drone squad):
    // the initial wave pours in on the burst cadence; once filled, each
    // death is replaced on the regular interval. A wipe below half strength
    // re-arms the burst, so the zone never runs dry.
    final regulars = zone.mobs.values.where((m) => !m.state.kind.boss).length;
    final target = zone.mobTarget + _bonusDroneQuota;
    if (regulars >= target) {
      zone.waveFilled = true;
    } else if (maxMobs > 0) {
      if (regulars * 2 < target) zone.waveFilled = false;
      if (_clock >= zone.nextMobSpawnAt) {
        _spawnMob(zone);
        zone.nextMobSpawnAt =
            _clock +
            (zone.waveFilled
                ? mobSpawnInterval
                : math.min(mobSpawnInterval, GameConfig.mobBurstInterval));
      }
    }

    // One boss stalks each zone; the next rises a while after the last falls.
    if (maxMobs > 0 &&
        _clock >= zone.nextBossAt &&
        !zone.mobs.values.any((m) => m.state.kind.boss)) {
      _spawnBoss(zone);
    }

    final zonePlayers = _zoneClients(zone.map.id).toList();
    for (final mob in zone.mobs.values) {
      final s = mob.state;
      final kind = s.kind;

      // Acquire the nearest living, unprotected player inside aggro range
      // (level-scaled: veteran mobs notice players from further away).
      // Protection begins as soon as the player's body touches a sanctuary,
      // rather than waiting for their centre point to cross the painted rim.
      Client? target;
      Client? safeOccupant;
      final aggro = kind.aggroRangeAt(s.level);
      var bestD2 = aggro * aggro;
      // Keep retreating beyond the acquisition radius; otherwise the mob can
      // cross that boundary, immediately fall back to random wander, and turn
      // back toward the sanctuary a frame later.
      var nearestSafeD2 = (aggro + 300) * (aggro + 300);
      for (final c in zonePlayers) {
        if (!c.state.alive || _clock < c.protectedUntil) continue;
        final d2 =
            (c.state.x - s.x) * (c.state.x - s.x) +
            (c.state.y - s.y) * (c.state.y - s.y);
        if (_inMobSafeZone(zone, c)) {
          if (d2 < nearestSafeD2) {
            nearestSafeD2 = d2;
            safeOccupant = c;
          }
          continue;
        }
        if (d2 < bestD2) {
          bestD2 = d2;
          target = c;
        }
      }

      double vx = 0, vy = 0;
      if (target != null) {
        final p = target.state;
        final dist = math.sqrt(bestD2);
        s.aim = math.atan2(p.y - s.y, p.x - s.x);
        final reach =
            kind.radius + GameConfig.playerRadius + GameConfig.mobAttackReach;
        // Chase until just inside claw range, then hold and swipe. Chase
        // speed and swipe cadence both sharpen with the mob's level.
        final chase = kind.speedAt(s.level);
        if (dist > reach * 0.8) {
          vx = math.cos(s.aim) * chase;
          vy = math.sin(s.aim) * chase;
        }
        if (dist <= reach && _clock >= mob.attackReadyAt) {
          mob.attackReadyAt = _clock + kind.attackCooldownAt(s.level);
          _mobClaw(mob, target);
        }
      } else if (safeOccupant != null) {
        // Make disengagement unmistakable: once a chased player reaches a
        // sanctuary, nearby mobs turn away and open space instead of falling
        // into a random wander that can look like continued boundary aggro.
        final p = safeOccupant.state;
        final away = math.atan2(s.y - p.y, s.x - p.x);
        s.aim = away;
        final retreat = kind.speed * 0.7;
        vx = math.cos(away) * retreat;
        vy = math.sin(away) * retreat;
        mob.rethinkAt = _clock + 0.5;
      } else {
        // Nobody around: amble in a direction, re-rolled every few seconds.
        if (_clock >= mob.rethinkAt) {
          mob.rethinkAt = _clock + 2 + _rng.nextDouble() * 3;
          mob.wanderAngle = _rng.nextDouble() * 2 * math.pi;
        }
        s.aim = mob.wanderAngle;
        final amble = kind.speed * GameConfig.mobWanderSpeedFactor;
        vx = math.cos(mob.wanderAngle) * amble;
        vy = math.sin(mob.wanderAngle) * amble;
      }

      s.moving = vx != 0 || vy != 0;
      if (!s.moving) continue;

      // Axis-separated slide (same shared collision as player movement) so
      // mobs skim along cover instead of sticking; a blocked wander re-rolls.
      // Safe zones block mob bodies exactly like walls, so sanctuaries stay
      // physically mob-free rather than just claw-free.
      final map = zone.map;
      bool mobBlocked(double px, double py) =>
          circleBlocked(px, py, radius: kind.radius, map: map) ||
          map.circleTouchesSafeZone(px, py, kind.radius);
      final nx = s.x + vx * dt;
      if (!mobBlocked(nx, s.y)) {
        s.x = nx;
      } else if (target == null) {
        mob.rethinkAt = 0;
      }
      final ny = s.y + vy * dt;
      if (!mobBlocked(s.x, ny)) {
        s.y = ny;
      } else if (target == null) {
        mob.rethinkAt = 0;
      }
      s.x = _clamp(s.x, kind.radius, map.w - kind.radius);
      s.y = _clamp(s.y, kind.radius, map.h - kind.radius);
    }
  }

  /// Roll a mob type from the zone's spawn weights (per [MobType.all] index).
  int _rollMobType(Zone zone) {
    final weights = zone.map.mobWeights;
    var total = 0.0;
    for (final w in weights) {
      total += w;
    }
    var roll = _rng.nextDouble() * (total <= 0 ? 1 : total);
    for (var i = 0; i < weights.length && i < MobType.all.length; i++) {
      roll -= weights[i];
      if (roll < 0) return i;
    }
    return 0;
  }

  /// How many regular mobs a zone holds for this server session, rolled in
  /// [minMobs]..[maxMobs] (a cap below the floor just becomes the cap, so
  /// tests can still run tiny — or zero — populations).
  int _rollMobTarget() => maxMobs <= minMobs
      ? maxMobs
      : minMobs + _rng.nextInt(maxMobs - minMobs + 1);

  /// Effective bonus-drone squad size: rides the same maxMobs kill-switch as
  /// the regular population and vanishes if the roster loses its Drone.
  int get _bonusDroneQuota =>
      maxMobs > 0 && MobType.droneType >= 0 ? bonusDrones : 0;

  /// Roll a spawn level from the zone's range (see [ZoneMap.mobLevelMin]).
  int _rollMobLevel(ZoneMap map) {
    final lo = math.min(map.mobLevelMin, map.mobLevelMax);
    final hi = math.max(map.mobLevelMin, map.mobLevelMax);
    return lo + _rng.nextInt(hi - lo + 1);
  }

  void _spawnMob(Zone zone) {
    // Top the bonus squad up first so the zone always holds its handful of
    // Drones; past that, the zone's weight table decides.
    final drones = zone.mobs.values
        .where((m) => m.state.type == MobType.droneType)
        .length;
    final type = drones < _bonusDroneQuota
        ? MobType.droneType
        : _rollMobType(zone);
    final level = _rollMobLevel(zone.map);
    // Away from players, outside cover, and never inside a sanctuary.
    final spawn = _spawnPoint(zone, mobRadius: MobType.all[type].radius);
    final id = 'm${_nextMobId++}';
    zone.mobs[id] = ServerMob(
      MobState(id: id, type: type, level: level, x: spawn.$1, y: spawn.$2),
    );
    final regulars = zone.mobs.values.where((m) => !m.state.kind.boss).length;
    stdout.writeln(
      '👾 $id (${MobType.all[type].name} lv$level) spawned in '
      '${zone.map.id} ($regulars/${zone.mobTarget + _bonusDroneQuota})',
    );
  }

  /// Raise the zone's boss: the [MobType.bossType] stat block, spawned
  /// [GameConfig.bossLevelBonus] levels above the zone's toughest regulars.
  void _spawnBoss(Zone zone) {
    final type = MobType.bossType;
    if (type < 0) return;
    final level =
        math.max(zone.map.mobLevelMin, zone.map.mobLevelMax) +
        GameConfig.bossLevelBonus;
    final kind = MobType.all[type];
    final spawn = _spawnPoint(zone, mobRadius: kind.radius);
    final id = 'm${_nextMobId++}';
    zone.mobs[id] = ServerMob(
      MobState(id: id, type: type, level: level, x: spawn.$1, y: spawn.$2),
    );
    zone.nextBossAt = double.infinity; // re-armed when this one falls
    stdout.writeln(
      '👑 $id (${kind.name} lv$level, '
      '${kind.hpAt(level)} hp) rises in ${zone.map.id}',
    );
  }

  /// Melee swipe. Reuses the regular hit/kill messages with the mob's id as
  /// the attacker; clients resolve the name for the feed and damage ping.
  void _mobClaw(ServerMob mob, Client victim) {
    final v = victim.state;
    final zone = _zoneOf(victim);
    // Defense in depth: acquisition already filters protected players, but
    // the damage boundary itself must uphold sanctuary/spawn protection too.
    if (!v.alive ||
        _clock < victim.protectedUntil ||
        _inMobSafeZone(zone, victim)) {
      return;
    }
    final dmg = mob.state.kind.damageAt(mob.state.level);
    v.hp = math.max(0, v.hp - dmg);
    _broadcastZone(
      victim.zoneId,
      {
        't': MsgType.hit,
        'target': v.id,
        'by': mob.state.id,
        'dmg': dmg,
        'hp': v.hp,
        'x': PlayerState.q(v.x),
        'y': PlayerState.q(v.y),
      },
      x: v.x,
      y: v.y,
    );
    if (v.hp <= 0) {
      _killPlayer(victim, byId: mob.state.id, byName: mob.state.kind.name);
    }
  }

  bool _inMobSafeZone(Zone zone, Client client) =>
      zone.map.circleTouchesSafeZone(
        client.state.x,
        client.state.y,
        GameConfig.playerRadius,
      );

  void _tick(double dt) {
    _clock += dt;

    for (final c in _clients.values.toList()) {
      if (!c.state.alive && c.respawnAt != 0 && _clock >= c.respawnAt) {
        final spawn = _spawnPoint(_zoneOf(c));
        c.state
          ..x = spawn.$1
          ..y = spawn.$2
          ..hp = _maxHpOf(c)
          ..alive = true;
        c.respawnAt = 0;
        c.protectedUntil = _clock + GameConfig.spawnProtection;
        c.moveBudget = 0;
        c.lastInputAt = _clock;
        _broadcastZone(c.zoneId, {
          't': MsgType.respawn,
          'id': c.state.id,
          'x': spawn.$1,
          'y': spawn.$2,
          'hp': c.state.hp,
        });
      }

      // Walk-on portals: standing on a pad moves you between zones.
      if (c.state.alive && _clock >= c.portalLockUntil) {
        for (final portal in _zoneOf(c).map.portals) {
          if (portal.contains(c.state.x, c.state.y)) {
            _transferZone(c, portal);
            break;
          }
        }
      }
    }

    // Persist progression on a slow heartbeat (plus on disconnect/stop).
    if (_clock >= _nextStoreFlushAt) {
      _nextStoreFlushAt = _clock + 10;
      _store.flush();
    }

    // The world persists and keeps evolving even when nobody is connected.
    for (final z in _zones.values) {
      _updateMobs(z, dt);
    }

    _broadcastSnapshots();
  }

  /// Area-of-interest snapshots: each client gets only their own zone's
  /// entities within [GameConfig.aoiRadius] of them (always themselves).
  void _broadcastSnapshots() {
    const r2 = GameConfig.aoiRadius * GameConfig.aoiRadius;
    final leaderboard =
        <LeaderboardRow>[
          for (final c in _clients.values)
            LeaderboardRow(
              id: c.state.id,
              name: c.state.name,
              level: c.state.level,
              kills: c.state.kills,
              deaths: c.state.deaths,
              gold: c.profile?.gold ?? 0,
            ),
        ]..sort((a, b) {
          final kills = b.kills.compareTo(a.kills);
          if (kills != 0) return kills;
          final level = b.level.compareTo(a.level);
          if (level != 0) return level;
          final deaths = a.deaths.compareTo(b.deaths);
          if (deaths != 0) return deaths;
          final gold = b.gold.compareTo(a.gold);
          return gold != 0 ? gold : a.name.compareTo(b.name);
        });
    final leaderboardJson = leaderboard.map((r) => r.toJson()).toList();
    for (final c in _clients.values) {
      final zone = _zoneOf(c);
      final cs = c.state;
      bool near(double x, double y) =>
          (x - cs.x) * (x - cs.x) + (y - cs.y) * (y - cs.y) <= r2;

      final players = <Map<String, dynamic>>[
        for (final other in _zoneClients(zone.map.id))
          if (identical(other, c) || near(other.state.x, other.state.y))
            other.state.toJson(),
      ];
      final mobs = <Map<String, dynamic>>[
        for (final m in zone.mobs.values)
          if (near(m.state.x, m.state.y)) m.state.toJson(),
      ];
      _send(c, {
        't': MsgType.snapshot,
        'players': players,
        'mobs': mobs,
        'lb': leaderboardJson,
        'on': _clients.length,
      });
    }
  }

  void _onDisconnect(Client client) {
    if (_clients.remove(client.state.id) == null) return; // never joined
    _store.markDirty();
    _store.flush();
    stdout.writeln('- ${client.state.id} left (${_clients.length} online)');
    _broadcast({'t': MsgType.leave, 'id': client.state.id});
  }

  void _send(Client c, Map<String, dynamic> m) {
    try {
      c.socket.add(encodeMsg(m));
    } catch (_) {
      /* socket closing */
    }
  }

  void _broadcast(Map<String, dynamic> m) {
    final data = encodeMsg(m);
    for (final c in _clients.values) {
      try {
        c.socket.add(data);
      } catch (_) {
        /* skip dead sockets */
      }
    }
  }

  /// Send to one zone's clients; when an event position is given, only to
  /// those with it inside their area of interest.
  void _broadcastZone(
    String zoneId,
    Map<String, dynamic> m, {
    double? x,
    double? y,
  }) {
    const r2 = GameConfig.aoiRadius * GameConfig.aoiRadius;
    final data = encodeMsg(m);
    for (final c in _zoneClients(zoneId)) {
      if (x != null && y != null) {
        final dx = c.state.x - x, dy = c.state.y - y;
        if (dx * dx + dy * dy > r2) continue;
      }
      try {
        c.socket.add(data);
      } catch (_) {
        /* skip dead sockets */
      }
    }
  }

  /// Pick a spawn away from the zone's crowd, outside walls and portal pads.
  /// Pass [mobRadius] when placing a mob so it never materializes inside
  /// (or overlapping) a safe zone; player spawns may land in sanctuaries.
  (double, double) _spawnPoint(Zone zone, {double? mobRadius}) {
    final map = zone.map;
    // Big-bodied mobs (the boss) need wider wall clearance than a player,
    // or they'd materialize overlapping cover and wedge there.
    final r = math.max(mobRadius ?? 0, GameConfig.playerRadius);
    for (var attempt = 0; attempt < 30; attempt++) {
      final x = r + _rng.nextDouble() * (map.w - 2 * r);
      final y = r + _rng.nextDouble() * (map.h - 2 * r);
      if (circleBlocked(x, y, radius: r + 8, map: map)) {
        continue;
      }
      // Never spawn someone standing on a teleporter.
      if (map.portals.any((p) => p.contains(x, y))) continue;
      if (mobRadius != null && map.circleTouchesSafeZone(x, y, mobRadius)) {
        continue;
      }
      var ok = true;
      for (final c in _zoneClients(map.id)) {
        if (!c.state.alive) continue;
        final d2 =
            (c.state.x - x) * (c.state.x - x) +
            (c.state.y - y) * (c.state.y - y);
        if (d2 < 260 * 260) {
          ok = false;
          break;
        }
      }
      if (ok) return (x, y);
    }
    return (map.w / 2, map.h / 2);
  }
}

double _clamp(double v, double lo, double hi) =>
    v < lo ? lo : (v > hi ? hi : v);
