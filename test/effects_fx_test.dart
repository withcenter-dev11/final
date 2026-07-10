/// Lifecycle tests for the combat FX components: every effect must remove
/// itself from the component tree once its lifespan completes, and the
/// muzzle flash must be gone in under 100 ms.
library;

import 'package:flame/game.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gun_arena/game/effects/bullet_tracer.dart';
import 'package:gun_arena/game/effects/muzzle_flash.dart';
import 'package:gun_arena/game/effects/spark_spatter.dart';

/// Minimal headless game harness (same steps flame_test performs).
Future<FlameGame> _pumpGame() async {
  final game = FlameGame();
  game.onGameResize(Vector2(800, 600));
  // ignore: invalid_use_of_internal_member
  await game.load();
  // ignore: invalid_use_of_internal_member
  game.mount();
  game.update(0);
  return game;
}

void _advance(FlameGame game, double seconds, {double step = 1 / 120}) {
  for (var t = 0.0; t < seconds; t += step) {
    game.update(step);
  }
  game.update(0); // flush pending removals
}

void main() {
  test('MuzzleFlashFX bursts instantly and is gone in under 100 ms', () async {
    final game = await _pumpGame();
    final fx = MuzzleFlashFX(Vector2(100, 100), 0.5);
    game.add(fx);
    game.update(0);
    expect(fx.isMounted, isTrue);

    _advance(game, 0.099);
    expect(fx.isMounted, isFalse);
    expect(game.children.contains(fx), isFalse);
  });

  test(
    'BulletTracerFX fades out and removes itself after its lifespan',
    () async {
      final game = await _pumpGame();
      final fx = BulletTracerFX.ray(
        origin: Vector2(50, 50),
        angle: 1.2,
        distance: 400,
      );
      game.add(fx);
      game.update(0);

      _advance(game, fx.life / 2);
      expect(fx.isMounted, isTrue, reason: 'still fading at half-life');

      _advance(game, fx.life);
      expect(fx.isMounted, isFalse);
      expect(game.children.contains(fx), isFalse);
    },
  );

  test('SparkSpatterFX removes itself once all debris has died', () async {
    final game = await _pumpGame();
    final fx = SparkSpatterFX(Vector2(200, 200), impactAngle: 2.0);
    game.add(fx);
    game.update(0);

    _advance(game, 0.1);
    expect(fx.isMounted, isTrue, reason: 'debris still flying at 100 ms');

    _advance(game, 2.0); // max particle life is well under this
    expect(fx.isMounted, isFalse);
    expect(game.children.contains(fx), isFalse);
  });

  test('blood variant of SparkSpatterFX also cleans itself up', () async {
    final game = await _pumpGame();
    final fx = SparkSpatterFX(
      Vector2(200, 200),
      impactAngle: -0.7,
      blood: true,
    );
    game.add(fx);
    game.update(0);

    _advance(game, 2.0);
    expect(fx.isMounted, isFalse);
  });
}
