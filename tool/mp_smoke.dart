/// End-to-end multiplayer smoke test (no Flutter, no GPU).
///
///   dart run tool/mp_smoke.dart
///
/// Boots the authoritative server in-process on an ephemeral port, connects
/// two real WebSocket clients, and drives join → move → shoot → hit → kill →
/// respawn, asserting the server behaves. Exits 0 on success, 1 on failure.
library;

import 'dart:async';
import 'dart:io';

import 'package:gun_arena/net/protocol.dart';
import 'package:gun_arena/server/game_server.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

int _failures = 0;
void check(bool ok, String label) {
  stdout.writeln('${ok ? "  ✓" : "  ✗ FAIL:"} $label');
  if (!ok) _failures++;
}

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
  bool has(bool Function(Map<String, dynamic>) p) => messages.any(p);
}

Future<void> settle([int ms = 220]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

Future<void> main() async {
  // Mobs are off: this smoke drives deterministic shooting lanes, and a
  // wandering mob soaking a shot would make it flaky.
  final server = GameServer(maxMobs: 0);
  await server.start(0, log: false); // 0 => OS picks a free port
  final url = 'ws://localhost:${server.port}';
  stdout.writeln('▶ server bound at $url\n');

  // ---- Two clients connect --------------------------------------------------
  final a = WebSocketChannel.connect(Uri.parse(url));
  await a.ready;
  final aIn = Inbox(a);
  a.sink.add(encodeMsg(joinMsg('Alice')));
  await settle();

  final b = WebSocketChannel.connect(Uri.parse(url));
  await b.ready;
  final bIn = Inbox(b);
  b.sink.add(encodeMsg(joinMsg('Bob')));
  await settle();

  final aWelcome = aIn.ofType(MsgType.welcome).firstOrNull;
  final bWelcome = bIn.ofType(MsgType.welcome).firstOrNull;
  check(aWelcome != null, 'Alice received welcome');
  check(bWelcome != null, 'Bob received welcome');
  final aId = aWelcome?['id'] as String?;
  final bId = bWelcome?['id'] as String?;
  check(
    aId != null && bId != null && aId != bId,
    'distinct player ids assigned ($aId, $bId)',
  );

  // ---- Position both in a clear line of fire --------------------------------
  // Placed via the in-process test hook: the network path validates movement
  // now, so arbitrary repositioning is deliberately impossible via inputs.
  server.placePlayerForTest(aId ?? '?', 100, 100);
  server.placePlayerForTest(bId ?? '?', 300, 100);
  a.sink.add(
    encodeMsg(inputMsg(x: 100, y: 100, aim: 0, moving: false, running: false)),
  );
  b.sink.add(
    encodeMsg(
      inputMsg(x: 300, y: 100, aim: 3.14, moving: false, running: false),
    ),
  );
  await settle();

  final snap = aIn.ofType(MsgType.snapshot).lastOrNull;
  check(
    snap != null && (snap['players'] as List).length == 2,
    'snapshot broadcasts both players',
  );

  // ---- Alice shoots Bob (straight along +x) ---------------------------------
  // Fresh joiners are spawn-protected; wait for that window to lapse first.
  stdout.writeln(
    '  … waiting ${GameConfig.spawnProtection}s '
    'for spawn protection to lapse',
  );
  await settle(((GameConfig.spawnProtection + 0.3) * 1000).round());
  a.sink.add(encodeMsg(fireMsg(x: 100, y: 100, angle: 0)));
  await settle();

  check(
    bIn.has((m) => m['t'] == MsgType.fire && m['id'] == aId),
    'Bob sees Alice\'s muzzle/tracer (fire relayed)',
  );
  final firstHit = aIn
      .ofType(MsgType.hit)
      .where((m) => m['target'] == bId && m['by'] == aId)
      .firstOrNull;
  check(firstHit != null, 'server registered a hit on Bob');
  if (firstHit != null) {
    check(
      (firstHit['dmg'] as num) > 0,
      'hit dealt damage (${firstHit['dmg']})',
    );
    check(
      (firstHit['hp'] as num) < GameConfig.maxHp,
      'Bob\'s hp dropped to ${firstHit['hp']}',
    );
  }

  // ---- Empty a magazine to secure the kill ----------------------------------
  for (var i = 0; i < 12; i++) {
    a.sink.add(encodeMsg(fireMsg(x: 100, y: 100, angle: 0)));
    await settle(60);
  }
  await settle();

  final kill = aIn
      .ofType(MsgType.kill)
      .where((m) => m['target'] == bId && m['by'] == aId)
      .firstOrNull;
  check(kill != null, 'Bob was eliminated (kill broadcast)');

  // A shot at a dead player must not register a new hit.
  final hitsBefore = aIn.ofType(MsgType.hit).length;
  a.sink.add(encodeMsg(fireMsg(x: 100, y: 100, angle: 0)));
  await settle();
  check(
    aIn.ofType(MsgType.hit).length == hitsBefore,
    'no damage dealt to an already-dead player',
  );

  // ---- Respawn after the delay ---------------------------------------------
  stdout.writeln('  … waiting ${GameConfig.respawnDelay}s for respawn');
  await settle(((GameConfig.respawnDelay + 0.4) * 1000).round());
  final respawn = bIn
      .ofType(MsgType.respawn)
      .where((m) => m['id'] == bId)
      .firstOrNull;
  check(respawn != null, 'Bob respawned');
  check(
    respawn != null && (respawn['hp'] as num) == GameConfig.maxHp,
    'Bob respawned at full hp',
  );

  // ---- Disconnect propagates ------------------------------------------------
  await b.sink.close();
  await settle();
  check(
    aIn.has((m) => m['t'] == MsgType.leave && m['id'] == bId),
    'Alice notified that Bob left',
  );

  await a.sink.close();
  await server.stop();

  // ---- Part 2: continuous-world progression ---------------------------------
  stdout.writeln('\n▶ continuous-world server (no rounds or score reset)');
  final ms = GameServer(maxMobs: 0);
  await ms.start(0, log: false);
  final url2 = 'ws://localhost:${ms.port}';

  final c = WebSocketChannel.connect(Uri.parse(url2));
  await c.ready;
  final cIn = Inbox(c);
  c.sink.add(encodeMsg(joinMsg('Carol')));
  final d = WebSocketChannel.connect(Uri.parse(url2));
  await d.ready;
  final dIn = Inbox(d);
  d.sink.add(encodeMsg(joinMsg('Dave')));
  await settle();

  final cId = cIn.ofType(MsgType.welcome).first['id'] as String;
  final dId = dIn.ofType(MsgType.welcome).first['id'] as String;

  // Snapshots contain world state only: no round phase or countdown.
  final ms0 = cIn.ofType(MsgType.snapshot).lastOrNull;
  check(
    ms0 != null && !ms0.containsKey('ph') && !ms0.containsKey('mt'),
    'snapshot has no round phase or countdown',
  );
  final initialBoard = (ms0?['lb'] as List?) ?? [];
  check(
    initialBoard.length == 2 &&
        initialBoard.every(
          (r) =>
              r is Map &&
              r.containsKey('lv') &&
              r.containsKey('k') &&
              r.containsKey('d') &&
              r.containsKey('g'),
        ),
    'global killboard carries level, kills, deaths, and gold',
  );

  // Spawn protection: an immediate shot must NOT register a hit.
  ms.placePlayerForTest(cId, 100, 200);
  ms.placePlayerForTest(dId, 300, 200);
  c.sink.add(
    encodeMsg(inputMsg(x: 100, y: 200, aim: 0, moving: false, running: false)),
  );
  d.sink.add(
    encodeMsg(inputMsg(x: 300, y: 200, aim: 0, moving: false, running: false)),
  );
  await settle(120);
  c.sink.add(encodeMsg(fireMsg(x: 100, y: 200, angle: 0)));
  await settle();
  check(
    cIn.ofType(MsgType.hit).isEmpty,
    'spawn protection blocks damage right after joining',
  );

  // Wait out the protection window, then land a kill in the persistent world.
  stdout.writeln(
    '  … waiting ${GameConfig.spawnProtection}s for protection to lapse',
  );
  await settle(((GameConfig.spawnProtection + 0.3) * 1000).round());
  for (var i = 0; i < 10; i++) {
    c.sink.add(encodeMsg(fireMsg(x: 100, y: 200, angle: 0)));
    await settle(60);
    if (cIn.ofType(MsgType.kill).isNotEmpty) break;
  }
  await settle();

  check(
    cIn.has(
      (m) => m['t'] == MsgType.kill && m['target'] == dId && m['by'] == cId,
    ),
    'kill is resolved without ending the world',
  );

  // The former intermission window passes without pausing or resetting state.
  stdout.writeln('  … verifying the world continues without a reset');
  await settle(2200);
  final persistent = cIn.ofType(MsgType.snapshot).lastOrNull;
  final persistentPlayers = ((persistent?['players'] as List?) ?? [])
      .cast<Map<String, dynamic>>();
  final carol = persistentPlayers.where((p) => p['id'] == cId).firstOrNull;
  check(
    carol != null && carol['k'] == 1,
    'session progress remains after the old round boundary',
  );

  await c.sink.close();
  await d.sink.close();
  await ms.stop();

  stdout.writeln(
    '\n${_failures == 0 ? "✅ ALL CHECKS PASSED" : "❌ $_failures CHECK(S) FAILED"}',
  );
  exit(_failures == 0 ? 0 : 1);
}
