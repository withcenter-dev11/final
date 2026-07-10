/// Gun Arena — a 2.5D multiplayer gun-fighting arena built with Flutter + Flame.
///
/// Entry point. Boots into the lobby ([MenuScreen]); from there the player
/// deploys into the live [GameScreen] which connects to the authoritative
/// WebSocket server in `bin/server.dart`.
library;

import 'package:flutter/material.dart';

import 'ui/menu_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const GunArenaApp());
}

class GunArenaApp extends StatelessWidget {
  const GunArenaApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Gun Arena',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF0C0E15),
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFFFF7043),
          brightness: Brightness.dark,
        ),
        fontFamily: 'monospace',
      ),
      home: const MenuScreen(),
    );
  }
}
