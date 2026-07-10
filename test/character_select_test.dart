/// The character-select feature's wire contract: the skin chosen in the
/// lobby rides the join message, the server sanitizes and echoes it, and
/// every other client sees it in welcome/snapshot player states.
@Timeout(Duration(minutes: 2))
library;

import 'package:flutter/material.dart' hide Characters;
import 'package:flutter_test/flutter_test.dart';
import 'package:gun_arena/game/render/actor_animation_set.dart';
import 'package:gun_arena/net/protocol.dart';
import 'package:gun_arena/server/game_server.dart';
import 'package:gun_arena/ui/character_select.dart';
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
  group('Characters roster', () {
    test('sanitize passes known ids and clamps everything else', () {
      expect(Characters.sanitize('male'), 'male');
      expect(Characters.sanitize('women'), 'women');
      expect(Characters.sanitize('spr_hacked_skin'), Characters.fallback);
      expect(Characters.sanitize(''), Characters.fallback);
      expect(Characters.sanitize(null), Characters.fallback);
    });

    test('PlayerState carries the character across the wire', () {
      final p = PlayerState(id: 'p1', name: 'x', x: 0, y: 0)
        ..character = 'women';
      final back = PlayerState.fromJson(decodeMsg(encodeMsg(p.toJson())));
      expect(back.character, 'women');
    });
  });

  group('CharacterSelect widget', () {
    testWidgets('every packed roster card is unlocked and selects', (
      tester,
    ) async {
      // Load the real bundled atlases first (real async I/O needs runAsync);
      // the widget's own preload then resolves instantly from the cache.
      await tester.runAsync(() => ActorAnimationSet.preload(Characters.all));

      String? picked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CharacterSelect(
              selected: 'male',
              onSelect: (id) => picked = id,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('RANGER'), findsOneWidget);
      expect(find.text('VALKYRIE'), findsOneWidget);

      // Both skins ship packed atlases now, so no card may be locked.
      expect(find.text('IN PRODUCTION'), findsNothing);
      await tester.tap(find.text('VALKYRIE'));
      expect(picked, 'women');

      await tester.tap(find.text('RANGER'));
      expect(picked, 'male');
    });
  });

  group('server join', () {
    late GameServer server;
    late WebSocketChannel a, b;
    late Inbox aIn, bIn;

    setUp(() async {
      server = GameServer(maxMobs: 0);
      await server.start(0, log: false);
    });

    tearDown(() async {
      await a.sink.close();
      await b.sink.close();
      await server.stop();
    });

    test('chosen skin is echoed to everyone; junk falls back', () async {
      final url = 'ws://localhost:${server.port}';
      a = WebSocketChannel.connect(Uri.parse(url));
      await a.ready;
      aIn = Inbox(a);
      a.sink.add(encodeMsg(joinMsg('Alice', character: 'women')));
      b = WebSocketChannel.connect(Uri.parse(url));
      await b.ready;
      bIn = Inbox(b);
      b.sink.add(encodeMsg(joinMsg('Bob', character: 'not_a_skin')));
      await settle();

      final aId = aIn.ofType(MsgType.welcome).first['id'] as String;
      final bId = bIn.ofType(MsgType.welcome).first['id'] as String;

      // Random spawns can land outside each other's area of interest, so
      // pin both players close together before reading snapshots.
      server.placePlayerForTest(aId, 200, 200);
      server.placePlayerForTest(bId, 260, 200);
      await settle();

      // Snapshots carry both skins; Bob's junk value was clamped.
      final snap = aIn.ofType(MsgType.snapshot).last;
      final characters = {
        for (final p in (snap['players'] as List).cast<Map<String, dynamic>>())
          p['id'] as String: PlayerState.fromJson(p).character,
      };
      expect(characters[aId], 'women');
      expect(
        characters[bId],
        Characters.fallback,
        reason: "Bob's junk skin should have been clamped to the fallback",
      );
    });
  });
}
