/// Camera shake: a rapid, decaying series of translational jolts applied to
/// the active [CameraComponent]'s viewfinder with [MoveEffect.by].
///
/// Each jolt sequence is balanced — its offsets sum to exactly zero — so
/// overlapping shakes (e.g. holding the trigger on full-auto) superimpose
/// freely without ever drifting the camera off its follow target.
library;

import 'dart:math' as math;

import 'package:flame/components.dart';
import 'package:flame/effects.dart';
import 'package:flutter/animation.dart' show Curves;

/// Marker subclass so concurrent shakes can be counted and capped.
class _ShakeEffect extends SequenceEffect {
  _ShakeEffect(super.effects);
}

extension CameraShake on CameraComponent {
  /// Never stack more than this many simultaneous shakes — sustained fire
  /// should feel punchy, not nauseating.
  static const int _maxConcurrent = 3;

  /// Kick the viewfinder [jolts] times toward random directions with
  /// decaying [intensity], returning exactly to rest after [duration].
  void shake({double intensity = 4.0, double duration = 0.12, int jolts = 4}) {
    final active = viewfinder.children.whereType<_ShakeEffect>().length;
    if (active >= _maxConcurrent) return;

    final rng = math.Random();
    final segment = duration / (jolts + 1);
    final moves = <Effect>[];
    final current = Vector2.zero();
    for (var i = 0; i < jolts; i++) {
      final falloff = 1 - i / jolts;
      final a = rng.nextDouble() * math.pi * 2;
      final target = Vector2(math.cos(a), math.sin(a)) * (intensity * falloff);
      moves.add(
        MoveEffect.by(target - current, EffectController(duration: segment)),
      );
      current.setFrom(target);
    }
    // Final leg returns the viewfinder to exactly where it started.
    moves.add(MoveEffect.by(-current, EffectController(duration: segment)));

    viewfinder.add(_ShakeEffect(moves));
  }

  /// Directional recoil punch: a single sharp kick opposite [angle] that
  /// eases back to rest. Balanced (out + back sum to zero) so full-auto
  /// punches stack without drifting the camera.
  void punch(double angle, {double amount = 3.0}) {
    final active = viewfinder.children.whereType<_ShakeEffect>().length;
    if (active >= _maxConcurrent) return;
    final kick = Vector2(-math.cos(angle), -math.sin(angle)) * amount;
    viewfinder.add(
      _ShakeEffect([
        MoveEffect.by(kick, EffectController(duration: 0.03)),
        MoveEffect.by(
          -kick,
          EffectController(duration: 0.09, curve: Curves.easeOut),
        ),
      ]),
    );
  }
}
