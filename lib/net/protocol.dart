/// Shared, pure-Dart network protocol used by BOTH the authoritative
/// game server (`bin/server.dart`) and the Flutter client (`lib/`).
///
/// It must never import `dart:io`, `dart:ui`, or Flutter — only `dart:math`
/// and `dart:convert` — so the same file compiles for the server VM and for
/// the (web/desktop) client.
library;

import 'dart:convert';
import 'dart:math' as math;

/// Tunable gameplay constants. Both sides read these so the simulation on the
/// server and the presentation on the client stay in agreement.
class GameConfig {
  GameConfig._();

  static const double worldW = 2400;
  static const double worldH = 1600;

  static const double playerRadius = 20;
  static const double moveSpeed = 230; // logical px / second
  static const double runMultiplier = 1.65;

  // Weapon (assault rifle style).
  static const double bulletRange = 950;
  static const double bulletSpeed = 2600; // visual tracer speed, px/s
  static const double bulletDamage = 16;
  static const double fireCooldown = 0.10; // seconds between shots
  static const double bulletSpread = 0.035; // radians of random spread
  static const int magazine = 30;
  static const double reloadTime = 1.6;

  // Locational damage on mobs: bullet damage is scaled by which part of the
  // body the shot lands on (see [HitZone] / [MobType.hitZoneFor]).
  static const double headshotMultiplier = 2.0;
  static const double bodyshotMultiplier = 1.0;
  static const double legshotMultiplier = 0.5;

  static const int maxHp = 100;
  static const double respawnDelay = 3.0;

  /// Fresh spawns can't take damage for this long; firing forfeits it early.
  static const double spawnProtection = 2.0;

  // Leveling: every level-up grants [attrPointsPerLevel] attribute points to
  // spend on one of the four combat stats (see [Attrs]). Allocations are
  // validated and persisted server-side; each per-point bonus below stacks on
  // top of the automatic per-level growth in [Progression].
  static const int attrPointsPerLevel = 3;
  static const int attrCap = 50; // per-attribute allocation ceiling
  static const int hpPerVit = 5; // max HP per VIT point
  static const double damagePerDmg = 0.015; // +1.5% gun damage per DMG point
  static const double staminaPerEnd = 8; // max stamina per END point
  static const double speedPerAgi = 0.005; // +0.5% move speed per AGI point

  // Stamina: the sprint fuel tank. Sprinting drains it, anything else refills
  // it, and an empty tank locks sprint out until it climbs back above
  // [sprintMinStamina] so the key can't be feathered at zero. Simulated
  // client-side like the rest of movement; END raises the pool.
  static const double maxStamina = 100;
  static const double staminaDrainPerSec = 20;
  static const double staminaRegenPerSec = 16;
  static const double sprintMinStamina = 20;

  // Mobs — server-driven AI hostiles. Each persistent zone holds
  // a population rolled between [minMobs] and [maxMobs]: the initial wave
  // pours in every [mobBurstInterval] seconds, then every kill is replaced
  // on the [mobSpawnInterval] cadence (bursting again if the zone is wiped
  // below half strength), so the arena never runs out of mobs. A mob ambles
  // around until a player enters [mobAggroRange], then chases and claws once
  // per [mobAttackCooldown]. Per-type stats live in [MobType]; mobs spawn at
  // a level rolled from the zone's [ZoneMap.mobLevelMin]..[mobLevelMax] and
  // their hp/damage/xp scale with it.
  static const int minMobs = 6;
  static const int maxMobs = 8;
  static const double mobSpawnInterval = 6.0;
  static const double mobBurstInterval = 0.5;

  /// A small always-Drone squad each zone holds on top of the rolled
  /// [minMobs]..[maxMobs] population — extra bodies that liven the field
  /// without raising the real threat level. Deliberately tiny.
  static const int bonusDrones = 2;

  // The boss: one per zone on top of the regular population, first rising
  // [bossFirstSpawn] seconds after server start and again [bossRespawn] seconds
  // after each one falls. It spawns [bossLevelBonus] levels above the zone's
  // toughest regulars.
  static const double bossFirstSpawn = 20.0;
  static const double bossRespawn = 45.0;
  static const int bossLevelBonus = 2;
  static const double mobAggroRange = 520;
  static const double mobAttackReach = 8; // gap beyond touching radii
  static const double mobAttackCooldown = 0.9;
  static const double mobWanderSpeedFactor = 0.45;

  /// Area-of-interest radius: each client's snapshots only carry entities
  /// within this range of them. Comfortably larger than the visible screen
  /// at gameplay zoom so nothing pops inside the viewport.
  static const double aoiRadius = 1200;

  /// XP for eliminating another player (mob XP lives on [MobType.xp]).
  static const int xpPlayerKill = 30;

  // Persistent rewards / consumables. Potions heal a percentage of the
  // level-scaled health pool, so they remain useful from level 1 to 60.
  static const int startingPotions = 3;
  static const double potionHealFraction = 0.40;
  static const double potionCooldown = 8.0;
  static const double potionDropChance = 0.22;
  static const int bossPotionDrop = 2;
  static const int goldPlayerKill = 12;
  static const int potionGoldCost = 25;

  static const int tickRateHz = 20; // server snapshot broadcast rate

  /// Remote players are rendered this far in the past, interpolating between
  /// two real snapshots — jitter-free at the cost of ~2 ticks of latency.
  static const double interpDelay = 0.12;

  /// Static cover/obstacles, shared so server hitscan and client rendering
  /// agree on where the walls are. Each entry is [x, y, w, h] (top-left).
  static const List<List<double>> obstacles = [
    [520, 360, 260, 60],
    [1650, 300, 60, 300],
    [1080, 720, 240, 240],
    [400, 1100, 320, 70],
    [1800, 1080, 70, 320],
    [900, 180, 70, 260],
    [1500, 1150, 300, 60],
    [220, 620, 60, 300],
  ];
}

/// Playable character skins. Each id doubles as the packed-atlas kind
/// (`assets/pc/<id>/`), so the client renders `assets/pc/male` for character
/// 'male'. Shared so the server can validate what clients claim at join.
class Characters {
  Characters._();

  static const List<String> all = ['male', 'women'];
  static const String fallback = 'male';

  /// Clamp an arbitrary wire value to a known character id.
  static String sanitize(String? id) =>
      id != null && all.contains(id) ? id : fallback;
}

/// Spendable attribute-point allocations, one counter per combat stat.
/// The field names double as the wire/spend keys ([keys]). Totals earned are
/// derived from level (see [Progression.totalPointsForLevel]), so only the
/// spent allocations need persisting — unspent can never drift or dupe.
class Attrs {
  Attrs({this.dmg = 0, this.vit = 0, this.end = 0, this.agi = 0});

  int dmg; // gun damage
  int vit; // max health
  int end; // max stamina
  int agi; // move speed

  static const List<String> keys = ['dmg', 'vit', 'end', 'agi'];

  int get spent => dmg + vit + end + agi;

  int operator [](String key) => switch (key) {
    'dmg' => dmg,
    'vit' => vit,
    'end' => end,
    'agi' => agi,
    _ => 0,
  };

  /// Add one point to [key]; unknown keys are ignored (callers validate).
  void add(String key) {
    switch (key) {
      case 'dmg':
        dmg++;
      case 'vit':
        vit++;
      case 'end':
        end++;
      case 'agi':
        agi++;
    }
  }

  Map<String, dynamic> toJson() => {
    'dmg': dmg,
    'vit': vit,
    'end': end,
    'agi': agi,
  };

  factory Attrs.fromJson(Map<String, dynamic>? j) => Attrs(
    dmg: (j?['dmg'] as num?)?.toInt() ?? 0,
    vit: (j?['vit'] as num?)?.toInt() ?? 0,
    end: (j?['end'] as num?)?.toInt() ?? 0,
    agi: (j?['agi'] as num?)?.toInt() ?? 0,
  );
}

/// Level curve shared by server (grants) and client (progress bar).
/// Total XP is the single persisted source of truth; level is derived.
class Progression {
  Progression._();

  static const int maxLevel = 60;

  /// Total XP required to *reach* [level]; level 1 is 0 XP.
  /// Quadratic curve: 100 to hit level 2, 290 for 3, 570 for 4, 940 for 5…
  static int xpForLevel(int level) {
    final n = (level - 1).clamp(0, maxLevel - 1);
    return n * (55 + 45 * n);
  }

  static int levelForXp(int xp) {
    var level = 1;
    while (level < maxLevel && xp >= xpForLevel(level + 1)) {
      level++;
    }
    return level;
  }

  /// Persistent combat growth. HP is deliberately linear and damage grows
  /// gently: every level is tangible without making a small level gap fatal.
  static int maxHpForLevel(int level) =>
      GameConfig.maxHp + (level.clamp(1, maxLevel) - 1) * 5;

  static double damageMultiplierForLevel(int level) =>
      1 + (level.clamp(1, maxLevel) - 1) * 0.025;

  static int bulletDamageForLevel(int level, {double falloff = 1}) =>
      (GameConfig.bulletDamage * damageMultiplierForLevel(level) * falloff)
          .round();

  static int potionHealingForLevel(int level) =>
      (maxHpForLevel(level) * GameConfig.potionHealFraction).round();

  // ---- Attribute points ----------------------------------------------------

  /// Total attribute points earned by [level] (spent + unspent).
  static int totalPointsForLevel(int level) =>
      (level.clamp(1, maxLevel) - 1) * GameConfig.attrPointsPerLevel;

  /// Points still available to spend. Derived, never stored: earned minus
  /// allocated, floored at zero so a rebalanced curve can't go negative.
  static int unspentPoints(int level, Attrs attrs) =>
      math.max(0, totalPointsForLevel(level) - attrs.spent);

  // Attribute-aware stat rollups: automatic per-level growth plus the
  // player's chosen allocations. These are what the server actually applies;
  // the *ForLevel forms above remain the zero-allocation baseline.

  static int maxHpFor(int level, Attrs attrs) =>
      maxHpForLevel(level) + attrs.vit * GameConfig.hpPerVit;

  static double damageMultiplierFor(int level, Attrs attrs) =>
      damageMultiplierForLevel(level) + attrs.dmg * GameConfig.damagePerDmg;

  static int bulletDamageFor(
    int level,
    Attrs attrs, {
    double falloff = 1,
    double zoneMultiplier = 1,
  }) =>
      (GameConfig.bulletDamage *
              damageMultiplierFor(level, attrs) *
              falloff *
              zoneMultiplier)
          .round();

  static double maxStaminaFor(Attrs attrs) =>
      GameConfig.maxStamina + attrs.end * GameConfig.staminaPerEnd;

  static double speedMultiplierFor(Attrs attrs) =>
      1 + attrs.agi * GameConfig.speedPerAgi;

  static int potionHealingFor(int level, Attrs attrs) =>
      (maxHpFor(level, attrs) * GameConfig.potionHealFraction).round();
}

/// Everything the world needs to know about a single player at one instant.
class PlayerState {
  PlayerState({
    required this.id,
    required this.name,
    required this.x,
    required this.y,
    this.aim = 0,
    this.hp = GameConfig.maxHp,
    this.moving = false,
    this.running = false,
    this.alive = true,
    this.kills = 0,
    this.deaths = 0,
    this.color = 0,
    this.level = 1,
    this.maxHp = GameConfig.maxHp,
    this.character = Characters.fallback,
  });

  final String id;
  String name;
  double x;
  double y;
  double aim; // facing / aim angle in radians
  int hp;
  bool moving;
  bool running;
  bool alive;
  int kills;
  int deaths;
  int color; // palette index for tinting
  int level; // derived from persistent XP, server-authoritative
  int maxHp; // level + VIT scaled pool, so remote HP bars stay honest
  String character; // chosen skin / atlas kind (see [Characters])

  /// 8-direction index (0..7) derived from the aim angle, used to pick a
  /// directional sprite once real texture-packed atlases are dropped in.
  int get dir8 {
    var a = aim % (2 * math.pi);
    if (a < 0) a += 2 * math.pi;
    return ((a / (2 * math.pi) * 8).round()) % 8;
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'n': name,
    'x': _r(x),
    'y': _r(y),
    'a': _r(aim),
    'hp': hp,
    'm': moving ? 1 : 0,
    'r': running ? 1 : 0,
    'al': alive ? 1 : 0,
    'k': kills,
    'd': deaths,
    'c': color,
    'lv': level,
    'mh': maxHp,
    'ch': character,
  };

  factory PlayerState.fromJson(Map<String, dynamic> j) => PlayerState(
    id: j['id'] as String,
    name: (j['n'] ?? 'player') as String,
    x: (j['x'] as num).toDouble(),
    y: (j['y'] as num).toDouble(),
    aim: (j['a'] as num?)?.toDouble() ?? 0,
    hp: (j['hp'] as num?)?.toInt() ?? GameConfig.maxHp,
    moving: (j['m'] ?? 0) == 1,
    running: (j['r'] ?? 0) == 1,
    alive: (j['al'] ?? 1) == 1,
    kills: (j['k'] as num?)?.toInt() ?? 0,
    deaths: (j['d'] as num?)?.toInt() ?? 0,
    color: (j['c'] as num?)?.toInt() ?? 0,
    level: (j['lv'] as num?)?.toInt() ?? 1,
    maxHp:
        (j['mh'] as num?)?.toInt() ??
        Progression.maxHpForLevel((j['lv'] as num?)?.toInt() ?? 1),
    character: Characters.sanitize(j['ch'] as String?),
  );

  static double _r(double v) => (v * 100).roundToDouble() / 100;

  /// Public quantizer for other files (e.g. the server) that want to shrink
  /// coordinates on the wire.
  static double q(double v) => _r(v);
}

/// One connected operator in the global MMO killboard. Unlike [PlayerState],
/// these compact rows are not area-of-interest filtered and contain no world
/// position, so players in other zones can be ranked without being rendered.
class LeaderboardRow {
  const LeaderboardRow({
    required this.id,
    required this.name,
    required this.level,
    required this.kills,
    required this.deaths,
    required this.gold,
  });

  final String id;
  final String name;
  final int level;
  final int kills;
  final int deaths;
  final int gold;

  Map<String, dynamic> toJson() => {
    'id': id,
    'n': name,
    'lv': level,
    'k': kills,
    'd': deaths,
    'g': gold,
  };

  factory LeaderboardRow.fromJson(Map<String, dynamic> j) => LeaderboardRow(
    id: j['id'] as String,
    name: (j['n'] ?? '?') as String,
    level: (j['lv'] as num?)?.toInt() ?? 1,
    kills: (j['k'] as num?)?.toInt() ?? 0,
    deaths: (j['d'] as num?)?.toInt() ?? 0,
    gold: (j['g'] as num?)?.toInt() ?? 0,
  );
}

/// Which part of a mob's body a bullet landed on.
///
/// The sim is a flat top-down plane, but sprites billboard upward from the
/// feet on screen (-y), so "height" comes from the shooter's crosshair: how
/// far up that billboard the aim point sits picks the zone. Shared so the
/// server's damage math and the client's hit feedback always agree.
enum HitZone {
  head('h', GameConfig.headshotMultiplier),
  body('b', GameConfig.bodyshotMultiplier),
  legs('l', GameConfig.legshotMultiplier);

  const HitZone(this.code, this.damageMultiplier);

  /// One-letter wire code carried in mobHit messages.
  final String code;
  final double damageMultiplier;

  static HitZone fromCode(String? code) => switch (code) {
    'h' => head,
    'l' => legs,
    _ => body,
  };
}

/// Base stat blocks for the mob roster; [MobState.type] indexes [all].
/// Live stats are the base scaled by the mob's level (see [hpAt] etc.) —
/// shared here so client HP bars and server damage always agree.
class MobType {
  const MobType({
    required this.name,
    required this.hp,
    required this.speed,
    required this.radius,
    required this.damage,
    required this.xp,
    required this.gold,
    this.boss = false,
  });

  final String name;
  final int hp; // base hp at level 1
  final double speed; // chase speed, px/s
  final double radius; // body/hitbox radius
  final int damage; // base claw damage per swipe at level 1
  final int xp; // base award at level 1 to whoever destroys it
  final int gold; // base currency award at level 1
  final bool boss; // spawned by the boss timer, never by the weight roll

  // Per-level growth: tanky first, hits a bit harder, pays out noticeably
  // more so higher zones are worth the trip.
  static const double hpGrowth = 0.18;
  static const double damageGrowth = 0.10;
  static const double xpGrowth = 0.22;

  // Behaviour sharpens with level too — higher-level mobs chase faster,
  // notice players from further away, and swipe more often. Each curve is
  // capped so end-zone mobs stay outrunnable (sprint beats every mob) and
  // the claw never becomes a blender.
  static const double speedGrowth = 0.025; // per level, capped below
  static const double speedGrowthCap = 0.40;
  static const double aggroGrowth = 0.02; // per level, capped below
  static const double aggroGrowthCap = 0.40;
  static const double cooldownDecay = 0.02; // per level, floored below
  static const double cooldownFloor = 0.65; // fraction of the base cooldown

  /// Visual body height above the feet, in world px. The atlas bakes
  /// 128px cells at the Droid's radius 20 with feet anchored at 0.85 of the
  /// cell (see the packing pipeline), and the body fills roughly two thirds
  /// of it — so the standing silhouette is about 4.2 radii tall.
  double get height => radius * 4.2;

  // Zone bands as fractions of [height] above the feet: below [legsTop] is
  // legs/feet, above [headBottom] is head, between is body.
  static const double legsTop = 0.40;
  static const double headBottom = 0.72;

  /// Classify where on this mob's billboard a shot aimed at world point
  /// ([aimX], [aimY]) lands, for a mob standing at ([mobX], [mobY]).
  ///
  /// A crosshair that isn't actually on the sprite — off to the side, past
  /// the crown, or below the ground footprint (spread, or a mob that walked
  /// into the line) — reads as center mass.
  HitZone hitZoneFor(double mobX, double mobY, double aimX, double aimY) {
    if ((aimX - mobX).abs() > radius * 1.6) return HitZone.body;
    final climb = (mobY - aimY) / height; // 0 at the feet, 1 at the crown
    if (climb < -0.35 || climb > 1.15) return HitZone.body;
    if (climb >= headBottom) return HitZone.head;
    if (climb <= legsTop) return HitZone.legs;
    return HitZone.body;
  }

  int hpAt(int level) => (hp * (1 + hpGrowth * (level - 1))).round();
  int damageAt(int level) =>
      (damage * (1 + damageGrowth * (level - 1))).round();
  int xpAt(int level) => (xp * (1 + xpGrowth * (level - 1))).round();
  int goldAt(int level) => (gold * (1 + 0.14 * (level - 1))).round();

  double speedAt(int level) =>
      speed * (1 + (speedGrowth * (level - 1)).clamp(0.0, speedGrowthCap));
  double aggroRangeAt(int level) =>
      GameConfig.mobAggroRange *
      (1 + (aggroGrowth * (level - 1)).clamp(0.0, aggroGrowthCap));
  double attackCooldownAt(int level) =>
      GameConfig.mobAttackCooldown *
      (1 - cooldownDecay * (level - 1)).clamp(cooldownFloor, 1.0);

  static const List<MobType> all = [
    MobType(
      name: 'Drone',
      hp: 40,
      speed: 210,
      radius: 14,
      damage: 8,
      xp: 10,
      gold: 3,
    ),
    MobType(
      name: 'Droid',
      hp: 90,
      speed: 145,
      radius: 20,
      damage: 14,
      xp: 20,
      gold: 8,
    ),
    MobType(
      name: 'Brute',
      hp: 180,
      speed: 85,
      radius: 28,
      damage: 22,
      xp: 45,
      gold: 18,
    ),
    // The boss: a walking raid. Slow enough to kite, tanky enough to need
    // the whole lobby, and a claw that deletes a third of your health bar.
    MobType(
      name: 'Boss',
      hp: 1200,
      speed: 115,
      radius: 40,
      damage: 32,
      xp: 350,
      gold: 125,
      boss: true,
    ),
  ];

  /// Index of the boss entry in [all]; -1 if the roster has none.
  static final int bossType = all.indexWhere((t) => t.boss);

  /// Index of the Drone entry in [all]; -1 if the roster has none. The
  /// bonus-drone squad (see [GameConfig.bonusDrones]) spawns this type.
  static final int droneType = all.indexWhere((t) => t.name == 'Drone');
}

/// Everything the world needs to know about one AI mob at one instant.
class MobState {
  MobState({
    required this.id,
    required this.type,
    required this.x,
    required this.y,
    this.aim = 0,
    this.level = 1,
    int? hp,
    this.alive = true,
    this.moving = false,
  }) : hp = hp ?? MobType.all[type % MobType.all.length].hpAt(level);

  final String id; // 'm1', 'm2', ... — distinct from player ids
  final int type; // index into MobType.all
  final int level; // rolled at spawn; scales hp/damage/xp (see MobType)
  double x;
  double y;
  double aim; // facing angle in radians
  int hp;
  bool alive;
  bool moving;

  MobType get kind => MobType.all[type % MobType.all.length];

  /// Full health for this mob's type at its level (client HP bars).
  int get maxHp => kind.hpAt(level);

  Map<String, dynamic> toJson() => {
    'id': id,
    'tp': type,
    'lv': level,
    'x': PlayerState._r(x),
    'y': PlayerState._r(y),
    'a': PlayerState._r(aim),
    'hp': hp,
    'al': alive ? 1 : 0,
    'm': moving ? 1 : 0,
  };

  factory MobState.fromJson(Map<String, dynamic> j) => MobState(
    id: j['id'] as String,
    type: (j['tp'] as num?)?.toInt() ?? 0,
    level: (j['lv'] as num?)?.toInt() ?? 1,
    x: (j['x'] as num).toDouble(),
    y: (j['y'] as num).toDouble(),
    aim: (j['a'] as num?)?.toDouble() ?? 0,
    hp: (j['hp'] as num?)?.toInt(),
    alive: (j['al'] ?? 1) == 1,
    moving: (j['m'] ?? 0) == 1,
  );
}

/// Message type tags (kept short to shrink the wire payload).
class MsgType {
  MsgType._();
  static const join = 'j'; // client -> server
  static const input = 'i'; // client -> server (movement/aim)
  static const fire = 'f'; // both directions
  static const reload = 'rl'; // client -> server (informational)
  static const usePotion = 'up'; // client -> server
  static const buyPotion = 'bp'; // client -> server (safe-zone vendor)
  static const spendAttr = 'sa'; // client -> server (allocate one point)
  static const ping = 'pg'; // client -> server (rtt probe)

  static const welcome = 'w'; // server -> client
  static const snapshot = 's'; // server -> client
  static const hit = 'h'; // server -> client
  static const kill = 'k'; // server -> client
  static const respawn = 'rs'; // server -> client
  static const leave = 'l'; // server -> client
  static const pong = 'po'; // server -> client (echoes ping ts)
  static const mobHit = 'mh'; // server -> client (bullet struck a mob)
  static const mobKill = 'mk'; // server -> client (mob destroyed)
  static const xpGain = 'xg'; // server -> client (xp awarded / level up)
  static const loot = 'lt'; // server -> client (gold / potion reward)
  static const potion = 'pt'; // server -> client (use result + inventory)
  static const attrs = 'at'; // server -> client (allocations + unspent)
  static const notice = 'nt'; // server -> client (world/progression feedback)
  static const purchase = 'pu'; // server -> client (vendor result)
  static const zoneChange = 'zc'; // server -> client (you moved zones)
}

/// Tiny helpers so both sides encode/decode identically.
String encodeMsg(Map<String, dynamic> m) => jsonEncode(m);

Map<String, dynamic> decodeMsg(String s) =>
    jsonDecode(s) as Map<String, dynamic>;

// ---- Client -> Server builders -------------------------------------------

Map<String, dynamic> joinMsg(String name, {String? character}) => {
  't': MsgType.join,
  'n': name,
  'ch': ?character,
};

Map<String, dynamic> inputMsg({
  required double x,
  required double y,
  required double aim,
  required bool moving,
  required bool running,
}) => {
  't': MsgType.input,
  'x': PlayerState._r(x),
  'y': PlayerState._r(y),
  'a': PlayerState._r(aim),
  'm': moving ? 1 : 0,
  'r': running ? 1 : 0,
};

Map<String, dynamic> fireMsg({
  required double x,
  required double y,
  required double angle,
  double? aimX,
  double? aimY,
}) => {
  't': MsgType.fire,
  'x': PlayerState._r(x),
  'y': PlayerState._r(y),
  'a': PlayerState._r(angle),
  // Crosshair world point, used server-side for locational damage on mobs;
  // a fire message without it simply deals body damage.
  if (aimX != null) 'tx': PlayerState._r(aimX),
  if (aimY != null) 'ty': PlayerState._r(aimY),
};

Map<String, dynamic> usePotionMsg() => {'t': MsgType.usePotion};

Map<String, dynamic> buyPotionMsg() => {'t': MsgType.buyPotion};

/// Ask the server to allocate one attribute point to [key] (see [Attrs.keys]).
Map<String, dynamic> spendAttrMsg(String key) => {
  't': MsgType.spendAttr,
  'k': key,
};

/// RTT probe; the server echoes [ts] back verbatim in a pong.
Map<String, dynamic> pingMsg(int ts) => {'t': MsgType.ping, 'ts': ts};
