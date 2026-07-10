/// Loads the packed sprite atlases baked by the texture-packer pipeline
/// (`assets/<pc|mob>/<name>/<name>.{atlas,png}`) and exposes them as
/// 6-state x 16-direction [SpriteAnimation] tables for actor rendering.
///
/// Region names follow the packing convention `<action>_<DIR16>` (for example
/// `walk_E`, `attack_SSW`) with frame order carried by `index:`. Atlases are
/// detected from the compiled AssetManifest, so a newly packed actor only
/// needs a rebuild — no code change.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flame/cache.dart';
import 'package:flame/components.dart';
import 'package:flame/sprite.dart' show SpriteAnimationTicker;
import 'package:flame_texturepacker/flame_texturepacker.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart' show AssetManifest, rootBundle;

/// Actor behaviours, in the packing pipeline's action order.
enum ActorState { idle, walk, attack, hit, death, run }

/// FLARE16 direction labels — the exact region-name suffixes the packing
/// pipeline writes, index 0 = East, going clockwise on a y-down screen.
const List<String> kDir16Labels = [
  'E',
  'ESE',
  'SE',
  'SSE',
  'S',
  'SSW',
  'SW',
  'WSW',
  'W',
  'WNW',
  'NW',
  'NNW',
  'N',
  'NNE',
  'NE',
  'ENE',
];

/// Screen-space angle (radians, +x right, +y down) to a FLARE16 index.
int dir16FromAngle(double angle) {
  final idx = (angle * 8 / math.pi).round(); // 22.5-degree buckets
  return ((idx % 16) + 16) % 16;
}

class ActorAnimationSet {
  ActorAnimationSet._(this._table, this._displayScales);

  /// `_table[state.index][dir16]` — null means the atlas lacks that action.
  final List<List<SpriteAnimation?>> _table;
  final Map<ActorState, double> _displayScales;

  /// Loaded sets by atlas kind, filled by [preload]; components read this.
  static final Map<String, ActorAnimationSet> byKind = {};

  // The packed-actor path `assets/<cat>/<name>/` sits outside Flame's default
  // `assets/images/` prefix, so both caches get an explicit 'assets/' prefix.
  static final AssetsCache _atlasAssets = AssetsCache(prefix: 'assets/');
  static final Images _atlasImages = Images(prefix: 'assets/');

  static Map<String, String>? _atlasCategories;

  /// action name -> (state, stepTime, loop). Attack/hit/death play once; the
  /// owning component decides when to restart them.
  static const List<(ActorState, String, double, bool)> _actions = [
    (ActorState.idle, 'idle', 0.12, true),
    (ActorState.walk, 'walk', 0.08, true),
    (ActorState.attack, 'attack', 0.05, false),
    (ActorState.hit, 'hit', 0.07, false),
    (ActorState.death, 'death', 0.10, false),
    (ActorState.run, 'run', 0.05, true),
  ];

  /// Animation for [state] facing [dir16]; falls back to idle if missing.
  SpriteAnimation? getDir16(ActorState state, int dir16) =>
      _table[state.index][dir16] ??
      (state == ActorState.run ? _table[ActorState.walk.index][dir16] : null) ??
      _table[ActorState.idle.index][dir16];

  /// Whether the atlas genuinely contains [state] for [dir16], without the
  /// idle/run compatibility fallbacks used by [getDir16].
  bool hasActionDir(ActorState state, int dir16) =>
      _table[state.index][dir16] != null;

  /// Whether every FLARE16 direction is explicitly packed for [state].
  bool hasCompleteAction(ActorState state) =>
      _table[state.index].every((animation) => animation != null);

  /// Display multiplier restoring actions baked smaller to avoid weapon
  /// clipping (`laryen.actionScale.<action>` metadata); 1.0 when absent.
  double displayScaleFor(ActorState state) => _displayScales[state] ?? 1.0;

  /// Load every atlas in [kinds] that exists in the bundle. Failures are
  /// swallowed per kind — components without a set fall back to vector art.
  static Future<void> preload(Iterable<String> kinds) async {
    for (final kind in kinds.toSet()) {
      if (byKind.containsKey(kind)) continue;
      final set = await _loadOrNull(kind);
      if (set != null) byKind[kind] = set;
    }
  }

  /// Bundled `.atlas` files under `assets/<pc|mob>/` -> {name: category}.
  static Future<Map<String, String>> _loadAtlasManifest() async {
    final m = await AssetManifest.loadFromAssetBundle(rootBundle);
    const cats = ['pc', 'mob'];
    final out = <String, String>{};
    for (final p in m.listAssets()) {
      if (!p.endsWith('.atlas')) continue;
      for (final cat in cats) {
        final dir = 'assets/$cat/';
        if (p.startsWith(dir)) {
          final name = p.substring(dir.length).split('/').first;
          if (name.isNotEmpty) out[name] = cat;
          break;
        }
      }
    }
    return out;
  }

  static Future<ActorAnimationSet?> _loadOrNull(String kind) async {
    try {
      final cat = (_atlasCategories ??= await _loadAtlasManifest())[kind];
      if (cat == null) {
        debugPrint('[actor] no atlas bundled for "$kind" — vector fallback');
        return null;
      }
      final atlasPath = '$cat/$kind/$kind.atlas';
      final atlas = await TexturePackerAtlas.load(
        atlasPath,
        images: _atlasImages,
        assets: _atlasAssets,
        assetsPrefix: '',
        // Render trimmed frames inside their original 128 cell box so the
        // foot anchor stays put even as trim margins change per frame.
        useOriginalSize: true,
      );
      var scales = const <ActorState, double>{};
      try {
        scales = _parseDisplayScales(await _atlasAssets.readFile(atlasPath));
      } catch (_) {
        /* metadata missing -> 1.0 */
      }
      return ActorAnimationSet._(_buildTable(atlas), scales);
    } catch (e) {
      debugPrint('[actor] atlas load failed for "$kind": $e — vector fallback');
      return null;
    }
  }

  static List<List<SpriteAnimation?>> _buildTable(TexturePackerAtlas atlas) {
    final table = List<List<SpriteAnimation?>>.generate(
      ActorState.values.length,
      (_) => List<SpriteAnimation?>.filled(16, null),
    );
    for (var dir = 0; dir < 16; dir++) {
      final suffix = kDir16Labels[dir];
      for (final (state, action, step, loop) in _actions) {
        final frames = atlas.findSpritesByName('${action}_$suffix');
        if (frames.isEmpty) continue;
        table[state.index][dir] = SpriteAnimation.spriteList(
          frames,
          stepTime: step,
          loop: loop,
        );
      }
    }
    return table;
  }

  /// `laryen.actionScale.<action>: <genScale>` header lines -> display
  /// multiplier `1/genScale` per state (mapped by action name, not index).
  static Map<ActorState, double> _parseDisplayScales(String atlasText) {
    const prefix = 'laryen.actionScale.';
    final actionToState = <String, ActorState>{
      for (final (state, action, _, _) in _actions) action: state,
    };
    final out = <ActorState, double>{};
    for (final raw in const LineSplitter().convert(atlasText)) {
      final line = raw.trim();
      if (!line.startsWith(prefix)) continue;
      final colon = line.indexOf(':');
      if (colon < 0) continue;
      final action = line.substring(prefix.length, colon).trim();
      final gen = double.tryParse(line.substring(colon + 1).trim());
      final state = actionToState[action];
      if (state == null || gen == null || gen <= 0) continue;
      out[state] = 1.0 / gen;
    }
    return out;
  }
}

/// Drives one actor's sprite playback: holds the current (state, direction)
/// animation and a private ticker, preserving loop phase across direction
/// changes so strafing doesn't reset the walk cycle.
class ActorSpriteDriver {
  ActorSpriteDriver(this.set, {double phaseSeed = 0}) : _stateTime = phaseSeed;

  final ActorAnimationSet set;

  ActorState _state = ActorState.idle;
  int _dir = 4; // facing S
  SpriteAnimation? _anim;
  SpriteAnimationTicker? _ticker;
  double _stateTime;

  ActorState get state => _state;

  /// True once a non-looping animation has played through.
  bool get done => _ticker?.isLastFrame ?? true;

  /// Switch to [state] facing [dir16]. A state change restarts the clip; a
  /// direction-only change re-enters the new clip at the same phase.
  void drive(ActorState state, int dir16, {bool restart = false}) {
    final changedState = state != _state || restart;
    if (!changedState && dir16 == _dir && _anim != null) return;
    final anim = set.getDir16(state, dir16);
    _state = state;
    _dir = dir16;
    if (anim == null) {
      _anim = null;
      _ticker = null;
      return;
    }
    if (changedState) _stateTime = 0;
    _anim = anim;
    _ticker = anim.createTicker();
    if (_stateTime > 0) {
      final total = _ticker!.totalDuration();
      final t = anim.loop
          ? _stateTime % total
          : math.min(_stateTime, total - 1e-4);
      if (t > 0) _ticker!.update(t);
    }
  }

  void update(double dt) {
    _stateTime += dt;
    _ticker?.update(dt);
  }

  /// Draw the current frame with its feet on the local origin (the packing
  /// pipeline aligns feet at 0.85 of the cell).
  void render(Canvas canvas, double size, {Paint? overridePaint}) {
    final sprite = _ticker?.getSprite();
    if (sprite == null) return;
    final s = size * set.displayScaleFor(_state);
    sprite.render(
      canvas,
      position: Vector2(-s / 2, -s * 0.85),
      size: Vector2.all(s),
      overridePaint: overridePaint,
    );
  }
}
