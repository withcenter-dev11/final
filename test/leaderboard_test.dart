import 'package:flutter_test/flutter_test.dart';
import 'package:gun_arena/net/net_client.dart';
import 'package:gun_arena/net/protocol.dart';
import 'package:gun_arena/server/game_server.dart';

Future<void> waitFor(bool Function() ready) async {
  for (var i = 0; i < 50 && !ready(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 40));
  }
  expect(ready(), isTrue, reason: 'timed out waiting for server state');
}

void main() {
  test(
    'global killboard includes players outside the local area of interest',
    () async {
      final server = GameServer(maxMobs: 0);
      final alice = NetClient();
      final bob = NetClient();
      await server.start(0, log: false);

      var alicePlayers = <PlayerState>[];
      var board = <LeaderboardRow>[];
      alice.onSnapshot = (players, mobs, leaderboard, online) {
        alicePlayers = players;
        board = leaderboard;
      };

      try {
        final url = 'ws://localhost:${server.port}';
        await alice.connect(url, 'Alice');
        await bob.connect(url, 'Bob');
        await waitFor(() => alice.myId != null && bob.myId != null);

        // Farther apart than aoiRadius: Bob must disappear from Alice's entity
        // snapshot while remaining visible in the global killboard.
        server.placePlayerForTest(alice.myId!, 100, 100);
        server.placePlayerForTest(bob.myId!, 2200, 1500);
        server.grantXpForTest(bob.myId!, Progression.xpForLevel(4));
        server.grantLootForTest(bob.myId!, gold: 123);

        await waitFor(
          () => board.any((r) => r.id == bob.myId && r.gold == 123),
        );

        expect(alicePlayers.any((p) => p.id == bob.myId), isFalse);
        expect(board.map((r) => r.id), containsAll([alice.myId, bob.myId]));

        final bobRow = board.singleWhere((r) => r.id == bob.myId);
        expect(bobRow.name, 'Bob');
        expect(bobRow.level, 4);
        expect(bobRow.kills, 0);
        expect(bobRow.deaths, 0);
        expect(bobRow.gold, 123);
        expect(
          board.first.id,
          bob.myId,
          reason: 'higher level breaks a tied kill count',
        );
      } finally {
        await alice.dispose();
        await bob.dispose();
        await server.stop();
      }
    },
  );
}
