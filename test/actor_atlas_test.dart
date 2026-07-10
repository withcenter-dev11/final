import 'package:flutter_test/flutter_test.dart';
import 'package:gun_arena/game/components/mob_component.dart';
import 'package:gun_arena/game/render/actor_animation_set.dart';
import 'package:gun_arena/net/protocol.dart';

/// Proves the packed atlases bundled in pubspec actually load and expose
/// baseline animations for all 16 directions, and all six explicit actions for
/// playable characters — no silent vector or idle/run compatibility fallback.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Every roster skin ships packed now (male + women/valkyrie), so the whole
  // roster is held to the no-silent-vector-fallback bar.
  final kinds = <String>{...Characters.all, ...MobComponent.atlasByType.values};

  test('every actor atlas loads with idle+walk in all 16 directions', () async {
    await ActorAnimationSet.preload(kinds);
    for (final kind in kinds) {
      final set = ActorAnimationSet.byKind[kind];
      expect(set, isNotNull, reason: 'atlas "$kind" failed to load');
      for (var dir = 0; dir < 16; dir++) {
        expect(
          set!.getDir16(ActorState.idle, dir),
          isNotNull,
          reason: '$kind idle dir $dir missing',
        );
        expect(
          set.getDir16(ActorState.walk, dir),
          isNotNull,
          reason: '$kind walk dir $dir missing',
        );
      }
    }
  });

  test(
    'every playable character packs all six actions without fallback',
    () async {
      await ActorAnimationSet.preload(Characters.all);
      for (final kind in Characters.all) {
        final set = ActorAnimationSet.byKind[kind];
        expect(set, isNotNull, reason: 'atlas "$kind" failed to load');
        for (final state in ActorState.values) {
          expect(
            set!.hasCompleteAction(state),
            isTrue,
            reason: '$kind ${state.name} is missing one or more directions',
          );
        }
      }
    },
  );

  test('every mob type name resolves to an atlas kind', () {
    // Guards the string-keyed map against MobType roster renames.
    const rosterNames = ['Drone', 'Droid', 'Brute'];
    for (final name in rosterNames) {
      expect(
        MobComponent.atlasByType.containsKey(name),
        isTrue,
        reason: 'mob type "$name" has no atlas mapping',
      );
    }
  });
}
