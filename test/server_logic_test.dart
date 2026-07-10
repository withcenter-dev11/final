/// Integration tests for the authoritative server's gameplay rules: movement
/// validation (speed budget, wall collision, teleport rejection) and hitscan
/// resolution (line of sight, falloff damage, muzzle-origin validation,
/// kills). Boots the real server on an ephemeral port and talks to it over
/// real WebSockets, exactly like a (possibly hostile) client would.
///
/// Mobs are disabled (maxMobs: 0) so a wandering mob can never soak a test
/// shot. Geometry: wall A = [520, 360, 260, 60] spans x 520..780, y 360..420,
/// so the y=390 line is a controlled shooting lane.
@Timeout(Duration(minutes: 2))
library;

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
}

Future<void> settle([int ms = 250]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  late GameServer server;
  late WebSocketChannel a, b;
  late Inbox aIn, bIn;
  late String aId, bId;

  /// Position of [id] according to the latest snapshot [inbox] has seen.
  ({double x, double y})? posOf(Inbox inbox, String id) {
    final snap = inbox.ofType(MsgType.snapshot).lastOrNull;
    if (snap == null) return null;
    for (final p in (snap['players'] as List).cast<Map<String, dynamic>>()) {
      if (p['id'] == id) {
        return (x: (p['x'] as num).toDouble(), y: (p['y'] as num).toDouble());
      }
    }
    return null;
  }

  setUp(() async {
    server = GameServer(maxMobs: 0);
    await server.start(0, log: false);
    final url = 'ws://localhost:${server.port}';

    a = WebSocketChannel.connect(Uri.parse(url));
    await a.ready;
    aIn = Inbox(a);
    a.sink.add(encodeMsg(joinMsg('Alice')));
    b = WebSocketChannel.connect(Uri.parse(url));
    await b.ready;
    bIn = Inbox(b);
    b.sink.add(encodeMsg(joinMsg('Bob')));
    await settle();

    aId = aIn.ofType(MsgType.welcome).first['id'] as String;
    bId = bIn.ofType(MsgType.welcome).first['id'] as String;
  });

  tearDown(() async {
    await a.sink.close();
    await b.sink.close();
    await server.stop();
  });

  void moveTo(WebSocketChannel ch, double x, double y) => ch.sink.add(
    encodeMsg(inputMsg(x: x, y: y, aim: 0, moving: true, running: true)),
  );

  void fireFrom(WebSocketChannel ch, double x, double y, double angle) =>
      ch.sink.add(encodeMsg(fireMsg(x: x, y: y, angle: angle)));

  group('movement validation', () {
    test('a teleport-sized input is ignored', () async {
      server.placePlayerForTest(aId, 200, 200);
      await settle();
      moveTo(a, 1200, 200);
      await settle();
      final p = posOf(aIn, aId)!;
      expect(p.x, closeTo(200, 0.5));
      expect(p.y, closeTo(200, 0.5));
    });

    test('one oversized step is granted only the speed budget', () async {
      server.placePlayerForTest(aId, 200, 200);
      await settle(300); // let the travel allowance refill to its cap
      moveTo(a, 350, 200); // asks for 150px in one input
      await settle();
      final p = posOf(aIn, aId)!;
      expect(p.x, greaterThan(230)); // some travel granted…
      expect(p.x, lessThan(315)); // …but capped well short of 350
      expect(p.y, closeTo(200, 0.5));
    });

    test('ordinary tick-sized movement passes through untouched', () async {
      server.placePlayerForTest(aId, 200, 200);
      await settle(150);
      for (var x = 215.0; x <= 275; x += 15) {
        moveTo(a, x, 200);
        await settle(100);
      }
      final p = posOf(aIn, aId)!;
      expect(p.x, closeTo(275, 0.5));
      expect(p.y, closeTo(200, 0.5));
    });

    test('the server stops movement at walls', () async {
      server.placePlayerForTest(aId, 480, 390); // just left of wall A
      await settle(300);
      moveTo(a, 560, 390); // client claims to be inside the wall
      await settle();
      final p = posOf(aIn, aId)!;
      expect(p.x, closeTo(500, 0.5)); // wall face minus player radius
      expect(p.y, closeTo(390, 0.5));
    });
  });

  group('hit resolution', () {
    test('clear line of sight lands a hit with falloff damage', () async {
      server.placePlayerForTest(aId, 100, 390);
      server.placePlayerForTest(bId, 400, 390);
      await settle((GameConfig.spawnProtection * 1000).round() + 200);

      fireFrom(a, 100, 390, 0);
      await settle();

      final hit = aIn
          .ofType(MsgType.hit)
          .where((m) => m['target'] == bId && m['by'] == aId)
          .firstOrNull;
      expect(hit, isNotNull, reason: 'straight shot at 300px must land');
      // damage = round(16 * (1 - 0.35 * 300/950)) at this distance
      expect(hit!['dmg'], 14);
      expect(hit['hp'], GameConfig.maxHp - 14);
      expect((hit['x'] as num).toDouble(), closeTo(400, 2));
    });

    test('a wall blocks the shot', () async {
      server.placePlayerForTest(aId, 100, 390);
      server.placePlayerForTest(bId, 820, 390); // behind wall A
      await settle((GameConfig.spawnProtection * 1000).round() + 200);

      fireFrom(a, 100, 390, 0);
      await settle();

      expect(
        aIn.ofType(MsgType.hit),
        isEmpty,
        reason: 'wall A spans x 520..780; the ray must stop there',
      );
    });

    test('a spoofed muzzle origin is snapped back to the body', () async {
      server.placePlayerForTest(aId, 100, 390);
      server.placePlayerForTest(bId, 820, 390);
      await settle((GameConfig.spawnProtection * 1000).round() + 200);

      // A legitimate muzzle offset is honoured…
      fireFrom(a, 130, 390, 0);
      await settle();
      var fires = bIn.ofType(MsgType.fire).where((m) => m['id'] == aId);
      expect((fires.last['x'] as num).toDouble(), closeTo(130, 0.5));

      // …but claiming to fire from beyond the wall is not: the shot is
      // re-anchored to the shooter, so the wall still blocks it.
      fireFrom(a, 810, 390, 0);
      await settle();
      fires = bIn.ofType(MsgType.fire).where((m) => m['id'] == aId);
      expect((fires.last['x'] as num).toDouble(), closeTo(100, 0.5));
      expect(aIn.ofType(MsgType.hit), isEmpty);
    });

    test(
      'repeated hits kill, credit the shooter, and respawn the victim',
      () async {
        server.placePlayerForTest(aId, 100, 390);
        server.placePlayerForTest(bId, 400, 390);
        await settle((GameConfig.spawnProtection * 1000).round() + 200);

        for (var i = 0; i < 12; i++) {
          fireFrom(a, 100, 390, 0);
          await settle(60);
          if (aIn.ofType(MsgType.kill).isNotEmpty) break;
        }
        await settle();

        final kill = aIn
            .ofType(MsgType.kill)
            .where((m) => m['target'] == bId && m['by'] == aId)
            .firstOrNull;
        expect(kill, isNotNull, reason: '8 hits × 14 dmg clear 100 hp');

        await settle((GameConfig.respawnDelay * 1000).round() + 400);
        final respawn = bIn
            .ofType(MsgType.respawn)
            .where((m) => m['id'] == bId)
            .firstOrNull;
        expect(respawn, isNotNull);
        expect(respawn!['hp'], GameConfig.maxHp);
      },
    );
  });
}
