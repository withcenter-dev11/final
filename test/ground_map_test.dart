import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:gun_arena/game/components/ground.dart';
import 'package:gun_arena/game/map/battle_map.dart';
import 'package:gun_arena/net/protocol.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('battle map covers the world grid with valid tiles', () {
    final map = BattleMap.generate();
    expect(map.tiles.length, BattleMap.rows);
    for (var r = 0; r < BattleMap.rows; r++) {
      expect(map.tiles[r].length, BattleMap.cols);
      for (var c = 0; c < BattleMap.cols; c++) {
        expect(map.tiles[r][c], inInclusiveRange(0, 15));
        expect(map.rots[r][c], inInclusiveRange(0, 3));
      }
    }
    // The highway must be continuous: west edge -> corner -> south edge.
    for (var c = 0; c < 24; c++) {
      expect(map.tiles[2][c], anyOf(Terrain.roadH, Terrain.roadCrater));
    }
    expect(map.tiles[2][24], Terrain.roadCorner);
    for (var r = 3; r < BattleMap.rows; r++) {
      expect(map.tiles[r][24], anyOf(Terrain.roadV, Terrain.roadCrater));
    }
  });

  test('ground loads the terrain sheet and renders non-blank pixels', () async {
    final ground = Ground();
    await ground.onLoad();

    final recorder = ui.PictureRecorder();
    ground.render(ui.Canvas(recorder));
    final image = await recorder.endRecording().toImage(
      GameConfig.worldW.toInt(),
      GameConfig.worldH.toInt(),
    );

    final raw = (await image.toByteData())!.buffer.asUint8List();
    var painted = 0;
    for (var i = 3; i < raw.length; i += 4) {
      if (raw[i] != 0) painted++;
    }
    // The tile batch must cover essentially the whole arena floor.
    expect(painted / (raw.length / 4), greaterThan(0.99));

    // Dump a full-map render for eyeballing; best-effort only.
    try {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      File(
        'outputs/ground_render.png',
      ).writeAsBytesSync(png!.buffer.asUint8List());
    } catch (_) {}
  });
}
