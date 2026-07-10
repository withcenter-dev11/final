import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gun_arena/game/game_stats.dart';
import 'package:gun_arena/net/protocol.dart';
import 'package:gun_arena/ui/hud.dart';

Widget _harness(GameStats stats, {VoidCallback? onLeave}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  home: Scaffold(
    backgroundColor: const Color(0xFF252A28),
    body: Hud(stats: stats, onLeave: onLeave ?? () {}),
  ),
);

void main() {
  testWidgets(
    'desktop HUD exposes the complete tactical information hierarchy',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final stats = GameStats();
      addTearDown(stats.dispose);
      stats.connection.value = 'connected';
      stats.kills.value = 7;
      stats.deaths.value = 2;
      stats.playersOnline.value = 5;
      stats.playerId.value = 'p1';
      stats.leaderboard.value = const [
        LeaderboardRow(
          id: 'p2',
          name: 'Bob',
          level: 12,
          kills: 9,
          deaths: 1,
          gold: 420,
        ),
        LeaderboardRow(
          id: 'p1',
          name: 'Alice',
          level: 3,
          kills: 7,
          deaths: 2,
          gold: 77,
        ),
      ];
      stats.ping.value = 38;
      stats.zoneName.value = 'Ashen Crossing';
      stats.level.value = 3;
      stats.xp.value = 420;
      stats.xpNext.value = 570;
      stats.gold.value = 77;
      stats.potions.value = 5;
      stats.attrPoints.value = 2;
      stats.attrs.value = Attrs(dmg: 1, vit: 2);
      String? spent;
      stats.onSpendAttribute = (key) => spent = key;

      var left = false;
      await tester.pumpWidget(_harness(stats, onLeave: () => left = true));

      expect(find.text('ONLINE KILLBOARD'), findsOneWidget);
      expect(find.text('SQUAD TELEMETRY'), findsNothing);
      expect(find.text('OPERATOR'), findsOneWidget);
      expect(find.text('GOLD'), findsOneWidget);
      expect(find.text('BOB'), findsOneWidget);
      expect(find.text('ALICE'), findsOneWidget);
      expect(find.text('420'), findsOneWidget);
      expect(find.text('COMBAT WINDOW'), findsNothing);
      expect(find.text('VITALS // OPERATOR'), findsOneWidget);
      expect(find.text('PRIMARY // AR'), findsOneWidget);
      expect(find.text('SECTOR // ASHEN CROSSING'), findsOneWidget);
      expect(find.text('LV 03'), findsOneWidget);
      expect(find.text('77 GOLD'), findsOneWidget);
      expect(find.text('Q  POTION ×5'), findsOneWidget);
      expect(find.text('MOVE'), findsOneWidget);
      expect(tester.takeException(), isNull);

      stats.statsPanelOpen.value = true;
      await tester.pump();
      expect(find.text('OPERATOR ATTRIBUTES'), findsOneWidget);
      expect(find.text('2 POINTS AVAILABLE'), findsOneWidget);
      expect(find.text('DAMAGE'), findsOneWidget);
      expect(find.text('VITALITY'), findsOneWidget);
      await tester.tap(find.text('DAMAGE'));
      expect(spent, 'dmg');

      // The sheet's scrim swallows the whole screen; close it before
      // reaching for anything underneath (in-game: C/ESC).
      stats.statsPanelOpen.value = false;
      await tester.pump();

      stats.bumpLevelUp();
      await tester.pump();
      expect(find.text('CLEARANCE LEVEL 3'), findsOneWidget);

      await tester.tap(find.text('EXFIL'));
      expect(left, isTrue);
    },
  );

  testWidgets(
    'HUD remains readable in compact view and reacts to danger states',
    (tester) async {
      tester.view.physicalSize = const Size(700, 500);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final stats = GameStats();
      addTearDown(stats.dispose);
      stats.connection.value = 'connected';
      stats.hp.value = 18;
      stats.ammo.value = 4;

      await tester.pumpWidget(_harness(stats));

      expect(find.text('CRITICAL'), findsOneWidget);
      expect(find.text('018'), findsOneWidget);
      expect(
        tester
            .widgetList<RichText>(find.byType(RichText))
            .any((text) => text.text.toPlainText().startsWith('04')),
        isTrue,
      );
      expect(find.text('SQUAD TELEMETRY'), findsNothing);
      expect(find.text('MOVE'), findsNothing);
      expect(tester.takeException(), isNull);

      stats.reloading.value = true;
      await tester.pump();
      expect(find.text('MAG SWAP'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
