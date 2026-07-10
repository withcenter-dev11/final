/// Central sound board. Wraps flame_audio behind small typed methods, with
/// AudioPools for the rapid-fire sounds (gunshots, hitmarkers, footsteps) so
/// they can overlap without allocation hitches.
///
/// Every call is guarded: if audio fails to initialize (headless test, web
/// autoplay restrictions, missing assets), the game plays on silently.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flame_audio/flame_audio.dart';

class Sfx {
  Sfx._();

  static bool _ready = false;
  static bool enabled = true;

  static List<AudioPool> _closeShots = const [];
  static List<AudioPool> _distantShots = const [];
  static int _closeShotCursor = 0;
  static int _distantShotCursor = 0;
  static AudioPool? _hitmarker;
  static AudioPool? _step;
  static AudioPool? _hurt;

  static Future<void> init() async {
    if (_ready) return;
    try {
      FlameAudio.audioCache.prefix = 'assets/audio/';
      await FlameAudio.audioCache.loadAll([
        'shot_1.wav',
        'shot_2.wav',
        'shot_3.wav',
        'shot_distant_1.wav',
        'shot_distant_2.wav',
        'hitmarker.wav',
        'hurt.wav',
        'dry.wav',
        'reload.wav',
        'step.wav',
        'death.wav',
        'respawn.wav',
        'kill.wav',
        'ui.wav',
        'ambient.wav',
      ]);
      _closeShots = await Future.wait([
        for (final file in ['shot_1.wav', 'shot_2.wav', 'shot_3.wav'])
          FlameAudio.createPool(file, maxPlayers: 6),
      ]);
      _distantShots = await Future.wait([
        for (final file in ['shot_distant_1.wav', 'shot_distant_2.wav'])
          FlameAudio.createPool(file, maxPlayers: 8),
      ]);
      _hitmarker = await FlameAudio.createPool('hitmarker.wav', maxPlayers: 4);
      _step = await FlameAudio.createPool('step.wav', maxPlayers: 3);
      _hurt = await FlameAudio.createPool('hurt.wav', maxPlayers: 3);
      _ready = true;
    } catch (_) {
      _ready = false; // stay silent, never crash the game over audio
    }
  }

  static void _play(String file, double volume) {
    if (!_ready || !enabled) return;
    unawaited(_playGuarded(file, volume));
  }

  static Future<void> _playGuarded(String file, double volume) async {
    try {
      await FlameAudio.play(file, volume: volume);
    } catch (_) {}
  }

  static void _pool(AudioPool? pool, double volume) {
    if (!_ready || !enabled || pool == null) return;
    unawaited(_poolGuarded(pool, volume));
  }

  static Future<void> _poolGuarded(AudioPool pool, double volume) async {
    try {
      await pool.start(volume: volume);
    } catch (_) {}
  }

  /// Plays a non-repeating rifle report appropriate to the listener.
  ///
  /// [distance01] is 0 at the listener and 1 at the edge of bullet range.
  /// Local fire gets the full close perspective. Remote fire crosses to a
  /// darker, reflected report once the shooter is no longer very close.
  static void shot({double distance01 = 0, bool local = true}) {
    final distance = distance01.clamp(0.0, 1.0).toDouble();
    final useClose = local || distance < 0.28;
    final pools = useClose ? _closeShots : _distantShots;
    if (pools.isEmpty) return;

    final int cursor;
    if (useClose) {
      cursor = _closeShotCursor++;
    } else {
      cursor = _distantShotCursor++;
    }

    // A curved falloff preserves presence in the middle distance while
    // leaving headroom for the player's weapon and hit-confirmation sounds.
    final volume = local
        ? 0.68
        : 0.14 + 0.38 * math.pow(1 - distance, 1.65).toDouble();
    _pool(pools[cursor % pools.length], volume);
  }

  static void hitmarker() => _pool(_hitmarker, 0.7);
  static void step({bool running = false}) =>
      _pool(_step, running ? 0.4 : 0.28);
  static void hurt() => _pool(_hurt, 0.8);

  static void dryFire() => _play('dry.wav', 0.6);
  static void reload() => _play('reload.wav', 0.7);
  static void death() => _play('death.wav', 0.8);
  static void respawn() => _play('respawn.wav', 0.7);
  static void kill() => _play('kill.wav', 0.8);
  static void ui() => _play('ui.wav', 0.5);
  static Future<void> startAmbient() async {
    if (!_ready || !enabled) return;
    try {
      await FlameAudio.bgm.play('ambient.wav', volume: 0.35);
    } catch (_) {}
  }

  static Future<void> stopAmbient() async {
    try {
      await FlameAudio.bgm.stop();
    } catch (_) {}
  }
}
