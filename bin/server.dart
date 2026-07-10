/// Gun Arena dedicated server launcher.
///
///   dart run bin/server.dart [--port 8080] [--save path/to/players.json]
///
/// The actual server lives in `lib/server/game_server.dart`. Player
/// progression (XP/level/zone) persists to the --save file across restarts;
/// pass --save '' to run stateless.
library;

import 'dart:io';

import 'package:gun_arena/server/game_server.dart';

Future<void> main(List<String> args) async {
  var port = 8080;
  var save = 'gun_arena_players.json';
  for (var i = 0; i < args.length - 1; i++) {
    if (args[i] == '--port') port = int.tryParse(args[i + 1]) ?? port;
    if (args[i] == '--save') save = args[i + 1];
  }
  final envPort = Platform.environment['PORT'];
  if (envPort != null) port = int.tryParse(envPort) ?? port;
  await GameServer(savePath: save.isEmpty ? null : save).start(port);
}
