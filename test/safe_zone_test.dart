// Safe zones: sanctuary rects where mobs never target, claw, or tread.
// Drives the real authoritative server in-process: a player standing inside
// a safe zone takes no mob damage and the mob body never crosses the rect;
// the same player one step outside gets clawed as usual.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';

import 'package:gun_arena/net/net_client.dart';
import 'package:gun_arena/net/protocol.dart';
import 'package:gun_arena/net/zones.dart';
import 'package:gun_arena/server/game_server.dart';

void main() {
  test('safe zone rects serialize over the wire and answer point tests', () {
    final arena = ZoneMap.arena;
    expect(arena.safeZones, isNotEmpty);

    final rt = ZoneMap.fromJson(arena.toJson());
    expect(rt.safeZones, arena.safeZones);

    final z = arena.safeZones.first; // [80, 80, 320, 320]
    expect(arena.inSafeZone(z[0] + z[2] / 2, z[1] + z[3] / 2), isTrue);
    expect(arena.inSafeZone(z[0] - 1, z[1]), isFalse);
    // A circle poking over the edge counts as touching; one clear of the
    // rect by more than its radius does not.
    expect(
      arena.circleTouchesSafeZone(z[0] + z[2] + 10, z[1] + 10, 14),
      isTrue,
    );
    expect(
      arena.circleTouchesSafeZone(z[0] + z[2] + 20, z[1] + 10, 14),
      isFalse,
    );
    expect(
      arena.circleTouchesSafeZone(
        z[0] - GameConfig.playerRadius / 2,
        z[1] + z[3] / 2,
        GameConfig.playerRadius,
      ),
      isTrue,
      reason: 'protection starts when the player body touches the rim',
    );
  });

  test('mobs neither attack players in a safe zone nor enter it', () async {
    // No auto-spawns: the only mob in the world is the one we drop.
    final server = GameServer(maxMobs: 0, mobSpawnInterval: 9999);
    await server.start(0, log: false);
    final client = NetClient();

    final sz = ZoneMap.arena.safeZones.first; // [80, 80, 320, 320]
    final safeX = sz[0] + sz[2] / 2, safeY = sz[1] + sz[3] / 2;

    MobState? lastMob;
    var mobEnteredZone = false;
    var hp = GameConfig.maxHp;
    client.onSnapshot = (players, mobs, leaderboard, online) {
      for (final p in players) {
        if (p.id == client.myId) hp = p.hp;
      }
      for (final m in mobs) {
        lastMob = m;
        if (ZoneMap.arena.inSafeZone(m.x, m.y)) mobEnteredZone = true;
      }
    };
    final damaged = Completer<void>();
    var hitCount = 0;
    client.onHit = (target, by, dmg, hp, x, y) {
      if (target == client.myId) {
        hitCount++;
        if (!damaged.isCompleted) damaged.complete();
      }
    };

    final welcomed = Completer<void>();
    client.onWelcome = (id, map, sx, sy, players, xp, level, xpNext) {
      if (!welcomed.isCompleted) welcomed.complete();
    };

    try {
      await client.connect('ws://localhost:${server.port}', 'sz-tester');
      await welcomed.future.timeout(const Duration(seconds: 5));

      // Park the player mid-sanctuary and drop a fast mob right outside,
      // well inside its aggro range.
      server.placePlayerForTest(client.myId!, safeX, safeY);
      server.spawnMobForTest(0, sz[0] + sz[2] + 50, safeY);

      // Let spawn protection lapse first, so any safety we then observe is
      // the zone's doing — then hold still under the mob's nose.
      await Future<void>.delayed(const Duration(milliseconds: 2200));
      server.placePlayerForTest(client.myId!, safeX, safeY);
      hp = GameConfig.maxHp;
      mobEnteredZone = false;
      await Future<void>.delayed(const Duration(milliseconds: 1500));

      expect(
        hp,
        GameConfig.maxHp,
        reason: 'a player inside a safe zone must never take mob damage',
      );
      expect(
        mobEnteredZone,
        isFalse,
        reason: 'mob bodies must never cross into a safe zone',
      );
      expect(lastMob, isNotNull, reason: 'the mob must stay in our AoI');

      // Control: step out next to wherever the mob wandered and the claws
      // must connect — proving the quiet above was the zone, not a dead mob.
      final m = lastMob!;
      var px = m.x + 40.0, py = m.y;
      if (ZoneMap.arena.inSafeZone(px, py) ||
          ZoneMap.arena.portals.any((p) => p.contains(px, py))) {
        px = m.x - 40.0;
      }
      server.placePlayerForTest(
        client.myId!,
        px.clamp(
          GameConfig.playerRadius,
          GameConfig.worldW - GameConfig.playerRadius,
        ),
        py.clamp(
          GameConfig.playerRadius,
          GameConfig.worldH - GameConfig.playerRadius,
        ),
      );
      await damaged.future.timeout(const Duration(seconds: 5));

      // Re-enter while the mob is actively engaged. It must drop aggro at
      // once, deal no follow-up claw damage, and visibly retreat from the pad.
      server.placePlayerForTest(client.myId!, safeX, safeY);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      final hitsAfterEntry = hitCount;
      final retreatStart = math.sqrt(
        (lastMob!.x - safeX) * (lastMob!.x - safeX) +
            (lastMob!.y - safeY) * (lastMob!.y - safeY),
      );
      // Retreat speed varies with pathing and snapshot cadence — poll until
      // the mob has clearly backed off rather than trusting one sample.
      var retreatEnd = retreatStart;
      final deadline = DateTime.now().add(const Duration(seconds: 4));
      while (retreatEnd <= retreatStart + 10 &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        retreatEnd = math.sqrt(
          (lastMob!.x - safeX) * (lastMob!.x - safeX) +
              (lastMob!.y - safeY) * (lastMob!.y - safeY),
        );
      }
      expect(
        hitCount,
        hitsAfterEntry,
        reason: 'entering a safe zone must immediately stop follow-up claws',
      );
      expect(
        retreatEnd,
        greaterThan(retreatStart + 10),
        reason: 'an aggroed mob must disengage and retreat from the sanctuary',
      );
    } finally {
      await client.dispose();
      await server.stop();
    }
  });
}
