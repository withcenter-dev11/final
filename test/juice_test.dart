// Headless checks for the polish layer: camera shake returns to rest, the
// target dummy's 100 ms white hit-flash, and floating damage numbers that
// rise, dissolve, and remove themselves.
import 'package:flame/effects.dart';
import 'package:flame/game.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gun_arena/game/components/target_dummy.dart';
import 'package:gun_arena/game/effects/camera_shake.dart';
import 'package:gun_arena/game/effects/floating_damage_text.dart';

void main() {
  testWidgets('camera shake jolts the viewfinder and ends where it started', (
    tester,
  ) async {
    final game = FlameGame();
    await tester.pumpWidget(GameWidget(game: game));
    await tester.pump();
    await tester.pump();

    final before = game.camera.viewfinder.position.clone();
    game.camera.shake(intensity: 6, duration: 0.12);

    await tester.pump(const Duration(milliseconds: 30));
    expect(
      game.camera.viewfinder.children.whereType<SequenceEffect>(),
      isNotEmpty,
      reason: 'a MoveEffect.by jolt sequence should be running mid-shake',
    );

    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(); // removal queued on finish is processed next frame
    final after = game.camera.viewfinder.position;
    expect(
      game.camera.viewfinder.children.whereType<SequenceEffect>(),
      isEmpty,
      reason: 'the shake removes itself once finished',
    );
    expect(
      (after - before).length,
      lessThan(0.01),
      reason: 'balanced jolts must return the camera exactly to rest',
    );
  });

  testWidgets('dummy flashes for 100 ms on damage and emits a damage number', (
    tester,
  ) async {
    final game = FlameGame();
    await tester.pumpWidget(GameWidget(game: game));
    await tester.pump();
    await tester.pump();

    final dummy = TargetDummy(position: Vector2(100, 100));
    game.world.add(dummy);
    await tester.pump();
    await tester.pump();

    dummy.takeDamage(16, impact: Vector2(100, 90));
    expect(dummy.hp, 84);
    expect(dummy.isFlashing, isTrue);

    await tester.pump(const Duration(milliseconds: 50));
    expect(
      dummy.isFlashing,
      isTrue,
      reason: 'still inside the 100 ms flash window',
    );

    await tester.pump(const Duration(milliseconds: 80));
    expect(dummy.isFlashing, isFalse, reason: 'flash over after 100 ms');

    expect(
      game.world.children.whereType<FloatingDamageText>(),
      hasLength(1),
      reason: 'one damage number per hit, spawned at the impact point',
    );
  });

  testWidgets('damage text drifts upward, dissolves, and removes itself', (
    tester,
  ) async {
    final game = FlameGame();
    await tester.pumpWidget(GameWidget(game: game));
    await tester.pump();
    await tester.pump();

    final text = FloatingDamageText('16', Vector2(50, 50));
    game.world.add(text);
    await tester.pump();
    await tester.pump();

    final y0 = text.position.y;
    await tester.pump(const Duration(milliseconds: 200));
    expect(text.position.y, lessThan(y0), reason: 'drifts up against Y');

    await tester.pump(const Duration(seconds: 1));
    await tester.pump(); // removal queued on expiry is processed next frame
    expect(
      text.isMounted,
      isFalse,
      reason: 'fully dissolved numbers free themselves from the tree',
    );
  });
}
