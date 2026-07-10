/// The arena floor: a war-torn battlefield tile map baked into a single
/// sprite batch (one drawAtlas call per frame), plus the glowing arena
/// border. Drawn far behind everything (very low priority).
library;

import 'dart:math' as math;
import 'dart:ui';

import 'package:flame/components.dart';
import 'package:flame/flame.dart';
import 'package:flame/sprite.dart';

import '../../net/zones.dart';
import '../map/battle_map.dart';
import '../palette.dart';

class Ground extends PositionComponent {
  /// Bakes the floor for [map]; defaults to the classic arena so zone-less
  /// callers (tests) keep working.
  Ground([this.map])
    : super(
        priority: -1000000,
        size: map == null
            ? Vector2(ZoneMap.arena.w, ZoneMap.arena.h)
            : Vector2(map.w, map.h),
      );

  final ZoneMap? map;

  /// Sheet geometry from tool/gen_terrain.py: 4x4 tiles of 256px content
  /// with 4px wrap-extruded padding on every side.
  static const double _src = 256;
  static const double _pad = 4;
  static const double _pitch = _src + 2 * _pad;

  late final SpriteBatch _batch;

  final Paint _border = Paint()
    ..color = Palette.wallEdge
    ..style = PaintingStyle.stroke
    ..strokeWidth = 6;

  @override
  Future<void> onLoad() async {
    final sheet = await Flame.images.load('map/terrain.png');
    _batch = SpriteBatch(sheet);

    final bake = BattleMap.generate(map: map);
    for (var r = 0; r < bake.rowCount; r++) {
      for (var c = 0; c < bake.colCount; c++) {
        final t = bake.tiles[r][c];
        _batch.add(
          source: Rect.fromLTWH(
            (t % 4) * _pitch + _pad,
            (t ~/ 4) * _pitch + _pad,
            _src,
            _src,
          ),
          offset: Vector2(
            (c + 0.5) * BattleMap.tileSize,
            (r + 0.5) * BattleMap.tileSize,
          ),
          rotation: bake.rots[r][c] * math.pi / 2,
          anchor: Vector2.all(_src / 2),
          scale: BattleMap.tileSize / _src,
        );
      }
    }
  }

  @override
  void render(Canvas canvas) {
    _batch.render(canvas);

    // Glowing zone border.
    canvas.drawRect(Rect.fromLTWH(0, 0, size.x, size.y), _border);
  }
}
