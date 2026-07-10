/// Data-driven world zones.
///
/// A [ZoneMap] is everything a client or the server needs to know about one
/// zone: its bounds, cover walls, portals to other zones, and the mob mix
/// that spawns there. The server owns the registry ([ZoneMap.registry]) and
/// ships the full map to each client over the wire (welcome / zoneChange),
/// so clients never need the registry to render or predict — a new zone is
/// a new entry here and nothing else.
///
/// Like [protocol] and [sim], this file must stay pure Dart (`dart:core`
/// only) so it compiles for the server VM and every client target.
library;

import 'protocol.dart';

/// A walk-on teleporter pad linking two zones. Rect coordinates are
/// top-left based, like [ZoneMap.obstacles] entries.
class Portal {
  const Portal({
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.toZone,
    required this.toX,
    required this.toY,
    required this.label,
    this.requiredLevel = 1,
  });

  final double x, y, w, h;
  final String toZone; // destination ZoneMap.id
  final double toX, toY; // arrival position in the destination zone
  final String label; // shown on the pad, e.g. the destination name
  final int requiredLevel; // minimum persistent level to cross

  bool contains(double px, double py) =>
      px >= x && px <= x + w && py >= y && py <= y + h;

  Map<String, dynamic> toJson() => {
    'x': x,
    'y': y,
    'w': w,
    'h': h,
    'to': toZone,
    'tx': toX,
    'ty': toY,
    'lb': label,
    'rl': requiredLevel,
  };

  factory Portal.fromJson(Map<String, dynamic> j) => Portal(
    x: (j['x'] as num).toDouble(),
    y: (j['y'] as num).toDouble(),
    w: (j['w'] as num).toDouble(),
    h: (j['h'] as num).toDouble(),
    toZone: j['to'] as String,
    toX: (j['tx'] as num).toDouble(),
    toY: (j['ty'] as num).toDouble(),
    label: (j['lb'] ?? '') as String,
    requiredLevel: (j['rl'] as num?)?.toInt() ?? 1,
  );
}

/// One zone's complete static description.
class ZoneMap {
  const ZoneMap({
    required this.id,
    required this.name,
    required this.w,
    required this.h,
    required this.obstacles,
    required this.portals,
    required this.mobWeights,
    this.mobLevelMin = 1,
    this.mobLevelMax = 1,
    required this.terrainSeed,
    this.safeZones = const [],
  });

  final String id;
  final String name;
  final double w, h;

  /// Cover walls, each [x, y, w, h] top-left — same shape as the original
  /// GameConfig.obstacles list so the shared sim consumes either.
  final List<List<double>> obstacles;

  final List<Portal> portals;

  /// Spawn weight per [MobType.all] index; higher = more common here.
  final List<double> mobWeights;

  /// Regular mobs spawn at a level rolled uniformly from this range; the
  /// zone's boss rises [GameConfig.bossLevelBonus] levels above the top.
  final int mobLevelMin;
  final int mobLevelMax;

  /// Seed for the client's deterministic terrain bake ([BattleMap]).
  final int terrainSeed;

  /// Sanctuary rects, each [x, y, w, h] top-left (same shape as
  /// [obstacles]). Mobs never target, claw, or enter these; players walk
  /// in and out freely.
  final List<List<double>> safeZones;

  /// True if the point (px, py) lies inside a safe zone. Used by the server
  /// to shield players from mob aggro and claws.
  bool inSafeZone(double px, double py) {
    for (final z in safeZones) {
      if (px >= z[0] && px <= z[0] + z[2] && py >= z[1] && py <= z[1] + z[3]) {
        return true;
      }
    }
    return false;
  }

  /// True if a circle at (px, py) overlaps a safe zone — the keep-out test
  /// for mob bodies (circle vs AABB, like the wall collision in sim.dart).
  bool circleTouchesSafeZone(double px, double py, double radius) {
    for (final z in safeZones) {
      final cx = px < z[0] ? z[0] : (px > z[0] + z[2] ? z[0] + z[2] : px);
      final cy = py < z[1] ? z[1] : (py > z[1] + z[3] ? z[1] + z[3] : py);
      final dx = px - cx, dy = py - cy;
      if (dx * dx + dy * dy < radius * radius) return true;
    }
    return false;
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'n': name,
    'w': w,
    'h': h,
    'ob': obstacles,
    'pt': portals.map((p) => p.toJson()).toList(),
    'mw': mobWeights,
    'lmn': mobLevelMin,
    'lmx': mobLevelMax,
    'ts': terrainSeed,
    'sf': safeZones,
  };

  factory ZoneMap.fromJson(Map<String, dynamic> j) => ZoneMap(
    id: j['id'] as String,
    name: (j['n'] ?? j['id']) as String,
    w: (j['w'] as num).toDouble(),
    h: (j['h'] as num).toDouble(),
    obstacles: [
      for (final o in (j['ob'] as List))
        [for (final v in (o as List)) (v as num).toDouble()],
    ],
    portals: [
      for (final p in ((j['pt'] as List?) ?? []))
        Portal.fromJson(p as Map<String, dynamic>),
    ],
    mobWeights: [
      for (final v in ((j['mw'] as List?) ?? [1.0])) (v as num).toDouble(),
    ],
    mobLevelMin: (j['lmn'] as num?)?.toInt() ?? 1,
    mobLevelMax: (j['lmx'] as num?)?.toInt() ?? 1,
    terrainSeed: (j['ts'] as num?)?.toInt() ?? 0,
    safeZones: [
      for (final z in ((j['sf'] as List?) ?? []))
        [for (final v in (z as List)) (v as num).toDouble()],
    ],
  );

  /// The starter zone new players spawn into.
  static const String defaultZoneId = 'arena';

  /// The classic arena, unchanged: same bounds and cover the game shipped
  /// with, now with a portal pad on the east edge leading out.
  static final ZoneMap arena = ZoneMap(
    id: 'arena',
    name: 'The Arena',
    w: GameConfig.worldW,
    h: GameConfig.worldH,
    obstacles: GameConfig.obstacles,
    portals: const [
      Portal(
        x: 2320,
        y: 720,
        w: 60,
        h: 160,
        toZone: 'outlands',
        toX: 160,
        toY: 1000,
        label: 'OUTLANDS',
        requiredLevel: 4,
      ),
    ],
    mobWeights: const [0.45, 0.40, 0.15],
    mobLevelMin: 1,
    mobLevelMax: 3,
    terrainSeed: 20260710,
    // NW staging sanctuary + a mob-free pocket around the east portal, so
    // arrivals from the Outlands never step out into a waiting claw.
    safeZones: const [
      [80, 80, 320, 320],
      [2160, 680, 240, 240],
    ],
  );

  /// A bigger, rougher zone: sparser cover, heavier mob mix. Dimensions are
  /// multiples of the 80px terrain tile so the ground bake fits exactly.
  static const ZoneMap outlands = ZoneMap(
    id: 'outlands',
    name: 'The Outlands',
    w: 2800,
    h: 2000,
    obstacles: [
      [640, 360, 320, 70],
      [1720, 280, 70, 360],
      [1240, 860, 280, 280],
      [420, 1320, 360, 70],
      [2160, 1220, 70, 380],
      [1010, 220, 70, 300],
      [1780, 1440, 340, 60],
      [260, 700, 60, 320],
      [2380, 520, 300, 60],
      [900, 1660, 300, 60],
    ],
    portals: [
      Portal(
        x: 40,
        y: 920,
        w: 60,
        h: 160,
        toZone: 'arena',
        toX: 2240,
        toY: 800,
        label: 'ARENA',
      ),
      Portal(
        x: 2600,
        y: 1700,
        w: 60,
        h: 160,
        toZone: 'vault',
        toX: 120,
        toY: 600,
        label: 'VAULT',
        requiredLevel: 6,
      ),
    ],
    mobWeights: [0.25, 0.45, 0.30],
    mobLevelMin: 4,
    mobLevelMax: 7,
    terrainSeed: 20260711,
    // Mob-free landing around the west portal — the only calm ground in an
    // otherwise heavier zone.
    safeZones: [
      [0, 840, 240, 320],
    ],
  );

  /// A tight underground dungeon: walled corridors instead of open ground,
  /// a brute-heavy elite mob mix, and the boss stalking the east chamber.
  /// Reached from the Outlands' south-east pad (level 6+); the only calm
  /// ground is the entry hall around the exit portal.
  static const ZoneMap vault = ZoneMap(
    id: 'vault',
    name: 'The Vault',
    w: 1600,
    h: 1200,
    obstacles: [
      // Entry hall walls funnel arrivals through a single east gap.
      [300, 200, 60, 420],
      [300, 720, 60, 280],
      // Serpentine corridors across the midsection.
      [520, 200, 700, 60],
      [520, 940, 700, 60],
      [640, 460, 320, 60],
      [1060, 620, 60, 320],
      // Boss chamber wall — enter over the top or through the south gap.
      [1300, 200, 60, 560],
    ],
    portals: [
      Portal(
        x: 40,
        y: 520,
        w: 60,
        h: 160,
        toZone: 'outlands',
        toX: 2500,
        toY: 1620,
        label: 'OUTLANDS',
      ),
      // Descent pad deep in the boss chamber — fight through to go deeper.
      Portal(
        x: 1480,
        y: 440,
        w: 60,
        h: 160,
        toZone: 'depths',
        toX: 120,
        toY: 600,
        label: 'DEPTHS',
        requiredLevel: 9,
      ),
    ],
    mobWeights: [0.10, 0.35, 0.55],
    mobLevelMin: 7,
    mobLevelMax: 9,
    terrainSeed: 20260712,
    // Mob-free entry hall around the exit portal.
    safeZones: [
      [0, 440, 240, 320],
    ],
  );

  /// Dungeon floor 2: the Vault's layout, one gear harder. Regulars run
  /// 10–13, almost all Droids and Brutes; the boss rises at 15. The return
  /// portal lands back in the Vault's safe entry hall.
  static const ZoneMap depths = ZoneMap(
    id: 'depths',
    name: 'Vault Depths',
    w: 1600,
    h: 1200,
    obstacles: [
      // Same corridor plan as the Vault — one floor down.
      [300, 200, 60, 420],
      [300, 720, 60, 280],
      [520, 200, 700, 60],
      [520, 940, 700, 60],
      [640, 460, 320, 60],
      [1060, 620, 60, 320],
      [1300, 200, 60, 560],
    ],
    portals: [
      Portal(
        x: 40,
        y: 520,
        w: 60,
        h: 160,
        toZone: 'vault',
        toX: 120,
        toY: 600,
        label: 'VAULT',
      ),
      Portal(
        x: 1480,
        y: 440,
        w: 60,
        h: 160,
        toZone: 'core',
        toX: 120,
        toY: 600,
        label: 'CORE',
        requiredLevel: 13,
      ),
    ],
    mobWeights: [0.05, 0.30, 0.65],
    mobLevelMin: 10,
    mobLevelMax: 13,
    terrainSeed: 20260713,
    safeZones: [
      [0, 440, 240, 320],
    ],
  );

  /// Dungeon floor 3, the bottom: Brute-dominated 14–18 regulars and the
  /// game's hardest boss (level 20). No deeper descent — clearing the Core
  /// boss is the endgame; the portal home lands in the Depths' entry hall.
  static const ZoneMap core = ZoneMap(
    id: 'core',
    name: 'Vault Core',
    w: 1600,
    h: 1200,
    obstacles: [
      [300, 200, 60, 420],
      [300, 720, 60, 280],
      [520, 200, 700, 60],
      [520, 940, 700, 60],
      [640, 460, 320, 60],
      [1060, 620, 60, 320],
      [1300, 200, 60, 560],
    ],
    portals: [
      Portal(
        x: 40,
        y: 520,
        w: 60,
        h: 160,
        toZone: 'depths',
        toX: 120,
        toY: 600,
        label: 'DEPTHS',
      ),
    ],
    mobWeights: [0.02, 0.23, 0.75],
    mobLevelMin: 14,
    mobLevelMax: 18,
    terrainSeed: 20260714,
    safeZones: [
      [0, 440, 240, 320],
    ],
  );

  /// Every zone the server runs, keyed by id.
  static final Map<String, ZoneMap> registry = {
    arena.id: arena,
    outlands.id: outlands,
    vault.id: vault,
    depths.id: depths,
    core.id: core,
  };
}
