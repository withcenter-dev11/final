// End-to-end mob spawn logic: an in-process authoritative server tops each
// zone up with mobs on its spawn cadence, holds the per-zone cap, and
// streams the nearby ones to a connected client through the regular
// (area-of-interest filtered) snapshots.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';

import 'package:gun_arena/net/net_client.dart';
import 'package:gun_arena/net/protocol.dart';
import 'package:gun_arena/net/sim.dart';
import 'package:gun_arena/net/zones.dart';
import 'package:gun_arena/server/game_server.dart';

void main() {
  test(
    'server fills each zone to the mob cap and streams nearby mobs',
    () async {
      // bonusDrones off: this test pins the population to exactly maxMobs.
      final server = GameServer(
        mobSpawnInterval: 0.05,
        maxMobs: 3,
        bonusDrones: 0,
      );
      await server.start(0, log: false);
      final client = NetClient();

      final mobsSeen = <String, MobState>{};
      final firstMob = Completer<void>();
      client.onSnapshot = (players, mobs, leaderboard, online) {
        for (final m in mobs) {
          mobsSeen[m.id] = m;
        }
        if (mobs.isNotEmpty && !firstMob.isCompleted) firstMob.complete();
      };

      try {
        await client.connect('ws://localhost:${server.port}', 'tester');
        while (client.myId == null) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        // Sit mid-arena so the AoI circle covers most of the zone.
        server.placePlayerForTest(client.myId!, 1200, 800);

        // The spawner must reach the per-zone cap…
        final deadline = DateTime.now().add(const Duration(seconds: 10));
        while (server.mobCountForTest(ZoneMap.defaultZoneId) < 3 &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(
          server.mobCountForTest(ZoneMap.defaultZoneId),
          3,
          reason: 'arena must fill to maxMobs',
        );

        // …and hold it there (no overshoot), in every zone.
        await Future<void>.delayed(const Duration(milliseconds: 400));
        for (final zoneId in ZoneMap.registry.keys) {
          expect(
            server.mobCountForTest(zoneId),
            lessThanOrEqualTo(3),
            reason: 'spawner must respect maxMobs in $zoneId',
          );
        }

        // A mob dropped right next to the player must stream over the wire.
        server.spawnMobForTest(0, 1150, 800);
        await firstMob.future.timeout(const Duration(seconds: 5));

        for (final m in mobsSeen.values) {
          expect(m.alive, isTrue);
          expect(
            m.hp,
            m.maxHp,
            reason: 'untouched mobs stay at their level-scaled full health',
          );
          expect(m.x, inInclusiveRange(0, GameConfig.worldW));
          expect(m.y, inInclusiveRange(0, GameConfig.worldH));
        }
      } finally {
        await client.dispose();
        await server.stop();
      }
    },
  );

  test('a fallen mob is replaced — the zone never runs out of mobs', () async {
    final server = GameServer(
      mobSpawnInterval: 0.05,
      minMobs: 2,
      maxMobs: 2,
      bonusDrones: 0, // deterministic two-mob population for the kill/replace
      bossFirstSpawnSeconds: 999,
    );
    await server.start(0, log: false);
    final client = NetClient();

    final killed = Completer<String>();
    client.onMobKill = (id, by) {
      if (!killed.isCompleted) killed.complete(id);
    };

    Future<void> waitForCount(int n) async {
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (server.mobCountForTest(ZoneMap.defaultZoneId) < n) {
        expect(
          DateTime.now().isBefore(deadline),
          isTrue,
          reason: 'population must reach $n',
        );
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
    }

    try {
      await client.connect('ws://localhost:${server.port}', 'exterminator');
      while (client.myId == null) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await waitForCount(2);
      final before = server
          .mobsForTest(ZoneMap.defaultZoneId)
          .map((m) => m.id)
          .toSet();

      // Gun a mob down through the real fire path: stand on clear ground
      // next to the server's own idea of the mob and shoot straight at it,
      // re-aiming every volley until the kill lands.
      final deadline = DateTime.now().add(const Duration(seconds: 15));
      while (!killed.isCompleted && DateTime.now().isBefore(deadline)) {
        final mobs = server.mobsForTest(ZoneMap.defaultZoneId);
        if (mobs.isNotEmpty) {
          final m = mobs.first;
          for (final (dx, dy) in [(120.0, 0.0), (-120.0, 0.0), (0.0, 120.0)]) {
            final px = m.x + dx, py = m.y + dy;
            if (px < 40 ||
                py < 40 ||
                px > GameConfig.worldW - 40 ||
                py > GameConfig.worldH - 40) {
              continue;
            }
            if (circleBlocked(px, py)) continue;
            final angle = math.atan2(m.y - py, m.x - px);
            if (wallDistance(px, py, angle) < 120) continue; // wall between
            server.placePlayerForTest(client.myId!, px, py);
            client.sendFire(px, py, angle);
            break;
          }
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final deadId = await killed.future.timeout(const Duration(seconds: 1));
      expect(before, contains(deadId));

      // The spawner tops the zone back up with a brand-new mob.
      await waitForCount(2);
      final after = server
          .mobsForTest(ZoneMap.defaultZoneId)
          .map((m) => m.id)
          .toSet();
      expect(
        after.difference(before),
        isNotEmpty,
        reason: 'replacement must be a new mob, not a survivor',
      );
    } finally {
      await client.dispose();
      await server.stop();
    }
  });

  test('a small bonus-drone squad rides on top of the population', () async {
    final server = GameServer(
      mobSpawnInterval: 0.05,
      minMobs: 2,
      maxMobs: 2,
      bonusDrones: 2,
      bossFirstSpawnSeconds: 999,
    );
    await server.start(0, log: false);
    try {
      // The spawner must reach target + squad (2 regulars + 2 drones)…
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      bool allFilled() => ZoneMap.registry.keys.every(
        (zoneId) => server.mobCountForTest(zoneId) >= 4,
      );
      while (!allFilled() && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      for (final zoneId in ZoneMap.registry.keys) {
        expect(
          server.mobCountForTest(zoneId),
          4,
          reason: '$zoneId must fill to mobTarget + bonusDrones',
        );
      }

      // …hold it there (the squad is additional, never a swarm)…
      await Future<void>.delayed(const Duration(milliseconds: 400));
      for (final zoneId in ZoneMap.registry.keys) {
        expect(
          server.mobCountForTest(zoneId),
          lessThanOrEqualTo(4),
          reason: 'bonus squad must not overshoot in $zoneId',
        );
      }

      // …and the squad slots are genuinely Drones, in every zone (the
      // weight roll alone can't promise that — e.g. Drone-light zones).
      for (final zoneId in ZoneMap.registry.keys) {
        final drones = server
            .mobsForTest(zoneId)
            .where((m) => m.type == MobType.droneType)
            .length;
        expect(
          drones,
          greaterThanOrEqualTo(2),
          reason: '$zoneId must hold at least bonusDrones Drones',
        );
      }
    } finally {
      await server.stop();
    }
  });

  test('bonus drones respect the maxMobs kill-switch', () async {
    final server = GameServer(
      mobSpawnInterval: 0.05,
      minMobs: 0,
      maxMobs: 0,
      bonusDrones: 2,
    );
    await server.start(0, log: false);
    try {
      // Plenty of time for a broken spawner to act at the 0.05s cadence.
      await Future<void>.delayed(const Duration(milliseconds: 400));
      for (final zoneId in ZoneMap.registry.keys) {
        expect(
          server.mobCountForTest(zoneId),
          0,
          reason: 'maxMobs 0 must disable the bonus squad too in $zoneId',
        );
      }
    } finally {
      await server.stop();
    }
  });

  test('the boss rises on its own timer with boss-grade stats', () async {
    final server = GameServer(
      mobSpawnInterval: 0.05,
      minMobs: 1,
      maxMobs: 1,
      bossFirstSpawnSeconds: 0.2,
    );
    await server.start(0, log: false);
    final client = NetClient();

    try {
      await client.connect('ws://localhost:${server.port}', 'boss-watcher');

      MobState? boss;
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (boss == null && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        for (final m in server.mobsForTest(ZoneMap.defaultZoneId)) {
          if (m.kind.boss) {
            boss = m;
            break;
          }
        }
      }

      expect(boss, isNotNull, reason: 'boss must rise after its delay');
      final b = boss!;
      expect(b.kind.name, 'Boss');
      expect(
        b.level,
        ZoneMap.arena.mobLevelMax + GameConfig.bossLevelBonus,
        reason: "boss spawns above the zone's toughest regulars",
      );
      expect(b.hp, b.maxHp);

      // Boss-grade: dwarfs the toughest regular at the same level.
      final brute = MobType.all[2];
      expect(b.maxHp, greaterThan(brute.hpAt(b.level) * 4));
      expect(b.kind.damageAt(b.level), greaterThan(brute.damageAt(b.level)));
      expect(b.kind.xpAt(b.level), greaterThan(brute.xpAt(b.level) * 4));

      // Only ever one boss stalks a zone at a time.
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final bosses = server
          .mobsForTest(ZoneMap.defaultZoneId)
          .where((m) => m.kind.boss)
          .length;
      expect(bosses, 1);
    } finally {
      await client.dispose();
      await server.stop();
    }
  });

  test('higher-level mobs are harder: faster, more alert, quicker claws', () {
    for (final kind in MobType.all) {
      // Every behaviour curve grows (or shrinks, for the cooldown) with
      // level on top of the existing hp/damage scaling.
      expect(kind.speedAt(5), greaterThan(kind.speedAt(1)));
      expect(kind.aggroRangeAt(5), greaterThan(kind.aggroRangeAt(1)));
      expect(kind.attackCooldownAt(5), lessThan(kind.attackCooldownAt(1)));
      expect(kind.speedAt(1), kind.speed);
      expect(kind.aggroRangeAt(1), GameConfig.mobAggroRange);
      expect(kind.attackCooldownAt(1), GameConfig.mobAttackCooldown);

      // Capped: the end of the curve flattens instead of running away.
      final cap = Progression.maxLevel;
      expect(kind.speedAt(cap), kind.speedAt(cap - 1));
      expect(
        kind.speedAt(cap),
        closeTo(kind.speed * (1 + MobType.speedGrowthCap), 0.001),
      );
      expect(kind.aggroRangeAt(cap), kind.aggroRangeAt(cap - 1));
      expect(
        kind.attackCooldownAt(cap),
        closeTo(GameConfig.mobAttackCooldown * MobType.cooldownFloor, 0.001),
      );

      // A sprinting player outruns every mob at every level.
      expect(
        kind.speedAt(cap),
        lessThan(GameConfig.moveSpeed * GameConfig.runMultiplier),
      );
    }
  });
}
