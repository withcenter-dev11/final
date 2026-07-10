/// Unit tests for the shared movement/ballistics sim (lib/net/sim.dart) —
/// the collision rules BOTH the client and the authoritative server run.
///
/// Geometry used throughout: wall A = GameConfig.obstacles[0] =
/// [520, 360, 260, 60] (x 520..780, y 360..420) and wall F =
/// obstacles[5] = [900, 180, 70, 260] (x 900..970, y 180..440).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:gun_arena/net/protocol.dart';
import 'package:gun_arena/net/sim.dart';

void main() {
  group('circleBlocked', () {
    test('inside a wall blocks', () {
      expect(circleBlocked(650, 390), isTrue);
    });

    test('open ground is free', () {
      expect(circleBlocked(100, 100), isFalse);
    });

    test('blocks within one radius of a face, free beyond it', () {
      expect(circleBlocked(505, 390), isTrue); // 15px from the face
      expect(circleBlocked(495, 390), isFalse); // 25px from the face
    });

    test('corners are round, not padded rectangles', () {
      // 15px diagonally off the corner: euclidean distance ~21 > radius 20.
      expect(circleBlocked(505, 345), isFalse);
      // 10px diagonally: distance ~14 < 20.
      expect(circleBlocked(510, 350), isTrue);
    });
  });

  group('movePlayer', () {
    test('walking into a wall stops one radius from the face', () {
      final r = movePlayer(450, 390, 600, 390);
      expect(r.x, closeTo(500, 0.1)); // 520 - playerRadius, flush contact
      expect(r.x, lessThanOrEqualTo(500));
      expect(r.y, 390);
    });

    test('slides along a wall instead of sticking', () {
      // Pressing diagonally down-right into wall A's left face: x pins at
      // the face while y keeps its full travel.
      final r = movePlayer(495, 380, 530, 430);
      expect(r.y, closeTo(430, 0.01)); // full travel on the free axis
      expect(r.x, closeTo(500, 0.2)); // hugging the face
      expect(circleBlocked(r.x, r.y), isFalse);
    });

    test('large steps cannot tunnel through a thin wall', () {
      // 200px jump straight across wall F (70px thick). An endpoint-only
      // check would land safely on the far side; the sweep must stop short.
      final r = movePlayer(850, 300, 1050, 300);
      expect(r.x, lessThan(881)); // 880 = 900 - playerRadius
      expect(r.y, 300);
      expect(circleBlocked(r.x, r.y), isFalse);
    });

    test('clamps to the world bounds', () {
      final r = movePlayer(30, 30, -100, -100);
      expect(r.x, GameConfig.playerRadius);
      expect(r.y, GameConfig.playerRadius);
    });
  });

  group('rays', () {
    test('rayAabb hits a box at the right distance', () {
      expect(rayAabb(0, 390, 1, 0, 520, 360, 260, 60), closeTo(520, 0.001));
      expect(rayAabb(650, 100, 0, 1, 520, 360, 260, 60), closeTo(260, 0.001));
    });

    test('rayAabb misses a box off the ray', () {
      expect(rayAabb(0, 100, 1, 0, 520, 360, 260, 60), isNull);
    });

    test('wallDistance clips at the nearest wall or bullet range', () {
      expect(wallDistance(100, 390, 0), closeTo(420, 0.001)); // wall A
      expect(
        wallDistance(100, 100, 0),
        GameConfig.bulletRange,
      ); // clear lane, full range
    });

    test('rayCircle hits the near surface and misses wide/behind', () {
      expect(rayCircle(0, 0, 1, 0, 100, 0, 20), closeTo(80, 0.001));
      expect(rayCircle(0, 0, 1, 0, 100, 25, 20), isNull); // passes wide
      expect(rayCircle(0, 0, 1, 0, -100, 0, 20), isNull); // behind
    });
  });
}
