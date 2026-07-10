/// Integration tests for the MMORPG foundations: XP grants and the level
/// curve, name-keyed persistence across reconnects AND server restarts,
/// area-of-interest snapshot filtering, and walk-on portal zone transfers.
/// Boots the real server on an ephemeral port and talks to it over real
/// WebSockets, like `server_logic_test.dart`.
@Timeout(Duration(minutes: 2))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gun_arena/net/protocol.dart';
import 'package:gun_arena/net/zones.dart';
import 'package:gun_arena/server/game_server.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// Buffers every decoded message from one client for later assertions.
class Inbox {
  Inbox(WebSocketChannel ch) {
    ch.stream.listen((d) {
      if (d is String) messages.add(decodeMsg(d));
    });
  }
  final List<Map<String, dynamic>> messages = [];

  Iterable<Map<String, dynamic>> ofType(String t) =>
      messages.where((m) => m['t'] == t);

  /// Player ids present in the newest snapshot seen so far.
  Set<String> lastSnapshotIds() {
    final snap = ofType(MsgType.snapshot).lastOrNull;
    if (snap == null) return {};
    return {
      for (final p in (snap['players'] as List).cast<Map<String, dynamic>>())
        p['id'] as String,
    };
  }

  /// The newest snapshot entry for player [id], if visible.
  Map<String, dynamic>? lastSnapshotPlayer(String id) {
    final snap = ofType(MsgType.snapshot).lastOrNull;
    if (snap == null) return null;
    for (final p in (snap['players'] as List).cast<Map<String, dynamic>>()) {
      if (p['id'] == id) return p;
    }
    return null;
  }
}

Future<void> settle([int ms = 250]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

/// Connect, join as [name], and wait for the welcome.
Future<(WebSocketChannel, Inbox, Map<String, dynamic>)> joinServer(
  int port,
  String name,
) async {
  final ch = WebSocketChannel.connect(Uri.parse('ws://localhost:$port'));
  await ch.ready;
  final inbox = Inbox(ch);
  ch.sink.add(encodeMsg(joinMsg(name)));
  for (var i = 0; i < 60 && inbox.ofType(MsgType.welcome).isEmpty; i++) {
    await settle(50);
  }
  final welcome = inbox.ofType(MsgType.welcome).firstOrNull;
  expect(welcome, isNotNull, reason: 'no welcome for "$name" within 3s');
  return (ch, inbox, welcome!);
}

void fireFrom(WebSocketChannel ch, double x, double y, double angle) =>
    ch.sink.add(encodeMsg(fireMsg(x: x, y: y, angle: angle)));

void main() {
  group('progression', () {
    test('level curve is monotonic and round-trips', () {
      expect(Progression.xpForLevel(1), 0);
      expect(Progression.xpForLevel(2), 100);
      for (var lv = 2; lv <= Progression.maxLevel; lv++) {
        expect(
          Progression.xpForLevel(lv),
          greaterThan(Progression.xpForLevel(lv - 1)),
        );
        expect(Progression.levelForXp(Progression.xpForLevel(lv)), lv);
        expect(Progression.levelForXp(Progression.xpForLevel(lv) - 1), lv - 1);
      }
      expect(Progression.maxHpForLevel(1), GameConfig.maxHp);
      expect(Progression.maxHpForLevel(10), 145);
      expect(
        Progression.bulletDamageForLevel(1),
        GameConfig.bulletDamage.round(),
      );
      expect(Progression.bulletDamageForLevel(10), 20);
      expect(Progression.potionHealingForLevel(1), 40);
      final build = Attrs(dmg: 2, vit: 3, end: 4, agi: 5);
      expect(
        Progression.maxHpFor(10, build),
        Progression.maxHpForLevel(10) + 3 * GameConfig.hpPerVit,
      );
      // A couple of DMG points (+3% on a 16-damage rifle) round away to the
      // same integer, by design — a real investment must clear rounding.
      expect(
        Progression.bulletDamageFor(10, build),
        greaterThanOrEqualTo(Progression.bulletDamageForLevel(10)),
      );
      expect(
        Progression.bulletDamageFor(10, Attrs(dmg: 10)),
        greaterThan(Progression.bulletDamageForLevel(10)),
      );
      expect(
        Progression.maxStaminaFor(build),
        GameConfig.maxStamina + 4 * GameConfig.staminaPerEnd,
      );
      expect(Progression.speedMultiplierFor(build), greaterThan(1));
    });

    test(
      'destroying a mob pays its XP through the real hit pipeline',
      () async {
        final server = GameServer(maxMobs: 0);
        await server.start(0, log: false);
        final (ch, inbox, welcome) = await joinServer(server.port, 'Alice');
        final id = welcome['id'] as String;

        try {
          server.placePlayerForTest(id, 100, 390);
          final mobId = server.spawnMobForTest(0, 300, 390); // Drone, 40 hp
          await settle();

          // Pump shots down the clear y=390 lane until the wreck drops.
          for (var i = 0; i < 12; i++) {
            fireFrom(ch, 100, 390, 0);
            await settle(80);
            if (inbox.ofType(MsgType.mobKill).isNotEmpty) break;
          }
          await settle();

          final kill = inbox
              .ofType(MsgType.mobKill)
              .where((m) => m['id'] == mobId && m['by'] == id)
              .firstOrNull;
          expect(kill, isNotNull, reason: '3 hits clear a 40 hp drone');

          final xp = inbox.ofType(MsgType.xpGain).firstOrNull;
          expect(xp, isNotNull);
          expect(xp!['g'], MobType.all[0].xp);
          expect(xp['xp'], MobType.all[0].xp);
          expect(xp['lv'], 1);
          expect(xp['lu'], 0);

          final loot = inbox.ofType(MsgType.loot).firstOrNull;
          expect(loot, isNotNull);
          expect(loot!['gg'], MobType.all[0].gold);
          expect(loot['gold'], MobType.all[0].gold);
        } finally {
          await ch.sink.close();
          await server.stop();
        }
      },
    );

    test(
      'crossing the threshold levels up, heals, and shows in snapshots',
      () async {
        final server = GameServer(maxMobs: 0);
        await server.start(0, log: false);
        final (ch, inbox, welcome) = await joinServer(server.port, 'Bob');
        final id = welcome['id'] as String;

        try {
          server.grantXpForTest(id, 150); // level 2 at 100 XP
          await settle();

          final xp = inbox.ofType(MsgType.xpGain).lastOrNull;
          expect(xp, isNotNull);
          expect(xp!['xp'], 150);
          expect(xp['lv'], 2);
          expect(xp['lu'], 1);
          expect(xp['nx'], Progression.xpForLevel(3));

          final me = inbox.lastSnapshotPlayer(id);
          expect(me, isNotNull);
          expect(me!['lv'], 2, reason: 'level rides every snapshot');
          expect(
            me['hp'],
            Progression.maxHpForLevel(2),
            reason: 'the ding heals to the new level-scaled full',
          );
        } finally {
          await ch.sink.close();
          await server.stop();
        }
      },
    );
  });

  group('economy and potions', () {
    test(
      'welcome seeds inventory and potion use heals once, then cools down',
      () async {
        final server = GameServer(maxMobs: 0);
        await server.start(0, log: false);
        final (ch, inbox, welcome) = await joinServer(server.port, 'Medic');
        final id = welcome['id'] as String;

        try {
          expect(welcome['gold'], 0);
          expect(welcome['pc'], GameConfig.startingPotions);
          expect(welcome['mh'], Progression.maxHpForLevel(1));

          server.damagePlayerForTest(id, 75);
          await settle();
          ch.sink.add(encodeMsg(usePotionMsg()));
          await settle();

          var result = inbox.ofType(MsgType.potion).lastOrNull;
          expect(result, isNotNull);
          expect(result!['ok'], 1);
          expect(result['heal'], Progression.potionHealingForLevel(1));
          expect(result['hp'], 65);
          expect(result['pc'], GameConfig.startingPotions - 1);
          expect((result['cd'] as num).toDouble(), greaterThan(0));

          ch.sink.add(encodeMsg(usePotionMsg()));
          await settle();
          result = inbox.ofType(MsgType.potion).last;
          expect(result['ok'], 0);
          expect(result['why'], contains('cooling down'));
          expect(
            result['pc'],
            GameConfig.startingPotions - 1,
            reason: 'a rejected use must never consume inventory',
          );

          // Gold has an immediate sink: sanctuary vendors sell replacement
          // potions, while the same request out in the combat zone is denied.
          server.grantLootForTest(id, gold: GameConfig.potionGoldCost);
          final safe = ZoneMap.arena.safeZones.first;
          server.placePlayerForTest(
            id,
            safe[0] + safe[2] / 2,
            safe[1] + safe[3] / 2,
          );
          ch.sink.add(encodeMsg(buyPotionMsg()));
          await settle();
          var purchase = inbox.ofType(MsgType.purchase).lastOrNull;
          expect(purchase, isNotNull);
          expect(purchase!['ok'], 1);
          expect(purchase['gold'], 0);
          expect(purchase['pc'], GameConfig.startingPotions);

          server.grantLootForTest(id, gold: GameConfig.potionGoldCost);
          server.placePlayerForTest(id, 800, 600);
          ch.sink.add(encodeMsg(buyPotionMsg()));
          await settle();
          purchase = inbox.ofType(MsgType.purchase).last;
          expect(purchase['ok'], 0);
          expect(purchase['why'], contains('safe zones'));
          expect(purchase['gold'], GameConfig.potionGoldCost);
        } finally {
          await ch.sink.close();
          await server.stop();
        }
      },
    );
  });

  group('persistence', () {
    test(
      'XP survives reconnects (name-keyed, case-insensitive) and restarts',
      () async {
        final dir = Directory.systemTemp.createTempSync('gun_arena_store');
        final path = '${dir.path}/players.json';

        var server = GameServer(maxMobs: 0, savePath: path);
        await server.start(0, log: false);
        final (ch1, _, w1) = await joinServer(server.port, 'Alice');
        server.grantXpForTest(w1['id'] as String, 150);
        server.grantLootForTest(w1['id'] as String, gold: 77, potions: 2);
        ch1.sink.add(encodeMsg(spendAttrMsg('dmg')));
        await settle();
        await ch1.sink.close();
        await settle(300); // disconnect flushes the store

        // Same name, different case: same profile.
        final (ch2, _, w2) = await joinServer(server.port, 'alice');
        expect(w2['xp'], 150);
        expect(w2['lv'], 2);
        expect(w2['gold'], 77);
        expect(w2['pc'], GameConfig.startingPotions + 2);
        expect((w2['at'] as Map<String, dynamic>)['dmg'], 1);
        expect(w2['ap'], GameConfig.attrPointsPerLevel - 1);
        await ch2.sink.close();
        await server.stop();

        // Cold restart from the same store file.
        server = GameServer(maxMobs: 0, savePath: path);
        await server.start(0, log: false);
        final (ch3, _, w3) = await joinServer(server.port, 'ALICE');
        expect(w3['xp'], 150, reason: 'profile must survive a server restart');
        expect(w3['lv'], 2);
        expect(w3['gold'], 77);
        expect(w3['pc'], GameConfig.startingPotions + 2);
        expect((w3['at'] as Map<String, dynamic>)['dmg'], 1);
        expect(w3['ap'], GameConfig.attrPointsPerLevel - 1);
        await ch3.sink.close();
        await server.stop();

        dir.deleteSync(recursive: true);
      },
    );
  });

  group('area of interest', () {
    test('snapshots only carry entities within aoiRadius', () async {
      final server = GameServer(maxMobs: 0);
      await server.start(0, log: false);
      final (chA, aIn, wA) = await joinServer(server.port, 'Alice');
      final (chB, _, wB) = await joinServer(server.port, 'Bob');
      final aId = wA['id'] as String, bId = wB['id'] as String;

      try {
        // Far apart (~2332px > 1200): invisible to each other.
        server.placePlayerForTest(aId, 200, 200);
        server.placePlayerForTest(bId, 2200, 1400);
        await settle(400);
        expect(
          aIn.lastSnapshotIds(),
          contains(aId),
          reason: 'you are always in your own snapshot',
        );
        expect(aIn.lastSnapshotIds(), isNot(contains(bId)));

        // Bob walks into range: he streams back in.
        server.placePlayerForTest(bId, 500, 200);
        await settle(400);
        expect(aIn.lastSnapshotIds(), containsAll([aId, bId]));
      } finally {
        await chA.sink.close();
        await chB.sink.close();
        await server.stop();
      }
    });
  });

  group('zones', () {
    test(
      'standing on a portal transfers zones and splits visibility',
      () async {
        final server = GameServer(maxMobs: 0);
        await server.start(0, log: false);
        final (chA, aIn, wA) = await joinServer(server.port, 'Alice');
        final (chB, bIn, wB) = await joinServer(server.port, 'Bob');
        final aId = wA['id'] as String, bId = wB['id'] as String;

        try {
          expect(wA['zone'], ZoneMap.defaultZoneId);

          // Bob stands near the arena portal; a new Alice is denied entry.
          server.placePlayerForTest(bId, 2100, 800);
          server.placePlayerForTest(aId, 2350, 800); // inside the portal rect
          await settle(400);
          expect(aIn.ofType(MsgType.zoneChange), isEmpty);
          final denied = aIn.ofType(MsgType.notice).lastOrNull;
          expect(denied, isNotNull);
          expect(denied!['text'], contains('level 4'));

          // Reaching the portal requirement unlocks the harder zone. Alice is
          // still standing on the pad, so the transfer happens after its
          // anti-spam lock expires.
          server.grantXpForTest(aId, Progression.xpForLevel(4));
          await settle(1700);

          final zc = aIn.ofType(MsgType.zoneChange).firstOrNull;
          expect(zc, isNotNull, reason: 'walking onto the pad must transfer');
          expect(zc!['zone'], 'outlands');
          final map = ZoneMap.fromJson(zc['map'] as Map<String, dynamic>);
          expect(map.id, 'outlands');
          expect((zc['x'] as num).toDouble(), 160);
          expect((zc['y'] as num).toDouble(), 1000);

          // Visibility splits along the zone boundary in both directions.
          expect(aIn.lastSnapshotIds(), contains(aId));
          expect(aIn.lastSnapshotIds(), isNot(contains(bId)));
          expect(bIn.lastSnapshotIds(), contains(bId));
          expect(bIn.lastSnapshotIds(), isNot(contains(aId)));

          // The arrival spot obeys the destination map's bounds.
          final me = aIn.lastSnapshotPlayer(aId)!;
          expect((me['x'] as num).toDouble(), inInclusiveRange(0, map.w));
          expect((me['y'] as num).toDouble(), inInclusiveRange(0, map.h));
        } finally {
          await chA.sink.close();
          await chB.sink.close();
          await server.stop();
        }
      },
    );
  });
}
