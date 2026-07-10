/// Integration tests for the attribute-point leveling system: point accrual
/// on level-up, server-validated spending (DMG/VIT/END/AGI), attribute-aware
/// damage and health pools, and persistence of allocations across reconnects
/// and server restarts. Boots the real server on an ephemeral port and talks
/// to it over real WebSockets, like `mmorpg_test.dart`.
@Timeout(Duration(minutes: 2))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gun_arena/net/protocol.dart';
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

void spend(WebSocketChannel ch, String key) =>
    ch.sink.add(encodeMsg(spendAttrMsg(key)));

/// Wait until [inbox] holds [n] attrs replies (spends are async round-trips).
Future<Map<String, dynamic>> nthAttrsReply(Inbox inbox, int n) async {
  for (var i = 0; i < 40 && inbox.ofType(MsgType.attrs).length < n; i++) {
    await settle(50);
  }
  final replies = inbox.ofType(MsgType.attrs).toList();
  expect(replies.length, greaterThanOrEqualTo(n), reason: 'no attrs reply #$n');
  return replies[n - 1];
}

void main() {
  group('attribute formulas', () {
    test('points accrue per level and unspent is derived', () {
      expect(Progression.totalPointsForLevel(1), 0);
      expect(Progression.totalPointsForLevel(2), GameConfig.attrPointsPerLevel);
      expect(
        Progression.totalPointsForLevel(Progression.maxLevel),
        (Progression.maxLevel - 1) * GameConfig.attrPointsPerLevel,
      );

      final a = Attrs(dmg: 2, vit: 1);
      expect(a.spent, 3);
      expect(
        Progression.unspentPoints(3, a),
        2 * GameConfig.attrPointsPerLevel - 3,
      );
      // A rebalanced (cheaper) curve can never go negative.
      expect(Progression.unspentPoints(1, a), 0);
    });

    test('attribute-aware stat rollups stack on the level baseline', () {
      final none = Attrs();
      expect(Progression.maxHpFor(5, none), Progression.maxHpForLevel(5));
      expect(
        Progression.maxHpFor(5, Attrs(vit: 4)),
        Progression.maxHpForLevel(5) + 4 * GameConfig.hpPerVit,
      );

      expect(
        Progression.damageMultiplierFor(1, Attrs(dmg: 10)),
        closeTo(1 + 10 * GameConfig.damagePerDmg, 1e-9),
      );
      expect(
        Progression.bulletDamageFor(1, none),
        Progression.bulletDamageForLevel(1),
      );
      expect(
        Progression.bulletDamageFor(1, Attrs(dmg: 10)),
        (GameConfig.bulletDamage * (1 + 10 * GameConfig.damagePerDmg)).round(),
      );

      expect(Progression.maxStaminaFor(none), GameConfig.maxStamina);
      expect(
        Progression.maxStaminaFor(Attrs(end: 5)),
        GameConfig.maxStamina + 5 * GameConfig.staminaPerEnd,
      );

      expect(Progression.speedMultiplierFor(none), 1.0);
      expect(
        Progression.speedMultiplierFor(Attrs(agi: 20)),
        closeTo(1 + 20 * GameConfig.speedPerAgi, 1e-9),
      );
    });

    test('Attrs and PlayerState round-trip their wire forms', () {
      final a = Attrs(dmg: 3, vit: 2, end: 1, agi: 4);
      final back = Attrs.fromJson(a.toJson());
      for (final k in Attrs.keys) {
        expect(back[k], a[k]);
      }

      final s = PlayerState(id: 'p1', name: 'x', x: 1, y: 2, maxHp: 145);
      expect(PlayerState.fromJson(s.toJson()).maxHp, 145);
      // Legacy snapshots without 'mh' fall back to the level baseline.
      final legacy = s.toJson()..remove('mh');
      legacy['lv'] = 10;
      expect(PlayerState.fromJson(legacy).maxHp, Progression.maxHpForLevel(10));
    });
  });

  group('spending attribute points', () {
    test('level-up banks points; VIT spend grows the live pool', () async {
      final server = GameServer(maxMobs: 0);
      await server.start(0, log: false);
      final (ch, inbox, welcome) = await joinServer(server.port, 'Spender');
      final id = welcome['id'] as String;

      try {
        expect(welcome['ap'], 0);
        expect(welcome['at'], {'dmg': 0, 'vit': 0, 'end': 0, 'agi': 0});

        server.grantXpForTest(id, 150); // level 2
        await settle();
        final xp = inbox.ofType(MsgType.xpGain).lastOrNull;
        expect(xp, isNotNull);
        expect(xp!['ap'], GameConfig.attrPointsPerLevel);

        spend(ch, 'vit');
        final r1 = await nthAttrsReply(inbox, 1);
        expect(r1['ok'], 1);
        expect((r1['at'] as Map)['vit'], 1);
        expect(r1['ap'], GameConfig.attrPointsPerLevel - 1);
        expect(
          r1['mh'],
          Progression.maxHpForLevel(2) + GameConfig.hpPerVit,
          reason: 'VIT raises the pool on the spot',
        );
        expect(
          r1['hp'],
          r1['mh'],
          reason: 'the new headroom arrives filled at full health',
        );

        // The bigger pool rides snapshots so other clients render it.
        await settle(300);
        final me = inbox.lastSnapshotPlayer(id);
        expect(me, isNotNull);
        expect(me!['mh'], Progression.maxHpForLevel(2) + GameConfig.hpPerVit);
      } finally {
        await ch.sink.close();
        await server.stop();
      }
    });

    test('rejects overspending and unknown attributes', () async {
      final server = GameServer(maxMobs: 0);
      await server.start(0, log: false);
      final (ch, inbox, welcome) = await joinServer(server.port, 'Greedy');
      final id = welcome['id'] as String;

      try {
        server.grantXpForTest(id, 150); // level 2 -> 3 points
        await settle();

        spend(ch, 'luck'); // not a real attribute
        final bad = await nthAttrsReply(inbox, 1);
        expect(bad['ok'], 0);
        expect(
          bad['ap'],
          GameConfig.attrPointsPerLevel,
          reason: 'a rejected spend must not consume a point',
        );

        for (var i = 0; i < GameConfig.attrPointsPerLevel; i++) {
          spend(ch, 'dmg');
        }
        final spent = await nthAttrsReply(
          inbox,
          1 + GameConfig.attrPointsPerLevel,
        );
        expect(spent['ok'], 1);
        expect((spent['at'] as Map)['dmg'], GameConfig.attrPointsPerLevel);
        expect(spent['ap'], 0);

        spend(ch, 'dmg'); // nothing left in the bank
        final broke = await nthAttrsReply(
          inbox,
          2 + GameConfig.attrPointsPerLevel,
        );
        expect(broke['ok'], 0);
        expect((broke['at'] as Map)['dmg'], GameConfig.attrPointsPerLevel);
      } finally {
        await ch.sink.close();
        await server.stop();
      }
    });

    test(
      'DMG points raise bullet damage through the real hit pipeline',
      () async {
        final server = GameServer(maxMobs: 0);
        await server.start(0, log: false);
        final (ch, inbox, welcome) = await joinServer(server.port, 'Gunner');
        final id = welcome['id'] as String;

        try {
          // Bank 3 points at level 2 and push them all into DMG.
          server.grantXpForTest(id, 150);
          await settle();
          for (var i = 0; i < GameConfig.attrPointsPerLevel; i++) {
            spend(ch, 'dmg');
          }
          await nthAttrsReply(inbox, GameConfig.attrPointsPerLevel);

          // Point-blank shot down the clear y=390 lane at a tanky Brute.
          server.placePlayerForTest(id, 100, 390);
          final mobId = server.spawnMobForTest(2, 160, 390); // Brute, 180 hp
          await settle();
          ch.sink.add(encodeMsg(fireMsg(x: 100, y: 390, angle: 0)));
          await settle(300);

          final hit = inbox
              .ofType(MsgType.mobHit)
              .where((m) => m['id'] == mobId)
              .firstOrNull;
          expect(hit, isNotNull, reason: 'the shot must land');
          final t = 60.0 - MobType.all[2].radius; // ray entry into the body
          final falloff = 1.0 - 0.35 * (t / GameConfig.bulletRange);
          expect(
            hit!['dmg'],
            Progression.bulletDamageFor(
              2,
              Attrs(dmg: GameConfig.attrPointsPerLevel),
              falloff: falloff,
            ),
            reason: 'server damage must include the DMG allocation',
          );
        } finally {
          await ch.sink.close();
          await server.stop();
        }
      },
    );
  });

  group('persistence', () {
    test('allocations survive reconnects and server restarts', () async {
      final dir = Directory.systemTemp.createTempSync('gun_arena_attrs');
      final path = '${dir.path}/players.json';

      var server = GameServer(maxMobs: 0, savePath: path);
      await server.start(0, log: false);
      final (ch1, in1, w1) = await joinServer(server.port, 'Keeper');
      // Exactly level 3 -> 6 banked points.
      server.grantXpForTest(w1['id'] as String, Progression.xpForLevel(3));
      await settle();
      spend(ch1, 'vit');
      spend(ch1, 'agi');
      await nthAttrsReply(in1, 2);
      await ch1.sink.close();
      await settle(300); // disconnect flushes the store
      await server.stop();

      // Cold restart from the same store file.
      server = GameServer(maxMobs: 0, savePath: path);
      await server.start(0, log: false);
      final (ch2, _, w2) = await joinServer(server.port, 'keeper');
      expect(w2['at'], {'dmg': 0, 'vit': 1, 'end': 0, 'agi': 1});
      expect(w2['ap'], 2 * GameConfig.attrPointsPerLevel - 2);
      expect(
        w2['mh'],
        Progression.maxHpForLevel(3) + GameConfig.hpPerVit,
        reason: 'the welcome pool must include the persisted VIT point',
      );
      await ch2.sink.close();
      await server.stop();

      dir.deleteSync(recursive: true);
    });

    test('pre-attribute (v2) profiles get their back pay', () {
      final profile = PlayerProfile.fromJson({
        'xp': Progression.xpForLevel(5),
        'k': 1,
        'd': 2,
        'g': 10,
        'p': 3,
        // no 'at' key — a store written before version 3
      });
      expect(profile.level, 5);
      expect(profile.attrs.spent, 0);
      expect(profile.unspent, 4 * GameConfig.attrPointsPerLevel);
    });
  });
}
