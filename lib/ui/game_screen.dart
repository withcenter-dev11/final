/// Hosts the running [ArenaGame]: a full-screen GameWidget with a pointer
/// listener feeding mouse aim/fire into the game, and the [Hud] on top.
library;

import 'package:flame/game.dart';
// `hide Characters`: material's grapheme-cluster type would collide with the
// protocol's character roster.
import 'package:flutter/material.dart' hide Characters;

import '../game/arena_game.dart';
import '../game/game_stats.dart';
import '../net/net_client.dart';
import '../net/protocol.dart';
import 'hud.dart';

class GameScreen extends StatefulWidget {
  const GameScreen({
    super.key,
    required this.playerName,
    required this.serverUrl,
    this.character = Characters.fallback,
  });

  final String playerName;
  final String serverUrl;

  /// Skin chosen on the lobby's character selector.
  final String character;

  @override
  State<GameScreen> createState() => _GameScreenState();
}

class _GameScreenState extends State<GameScreen> {
  late final NetClient _net;
  late final GameStats _stats;
  late final ArenaGame _game;

  @override
  void initState() {
    super.initState();
    _net = NetClient();
    _stats = GameStats();
    _game = ArenaGame(
      net: _net,
      playerName: widget.playerName,
      serverUrl: widget.serverUrl,
      stats: _stats,
      character: widget.character,
    );
  }

  @override
  void dispose() {
    _net.dispose();
    _stats.dispose();
    super.dispose();
  }

  void _leave() {
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0C0E15),
      body: Listener(
        onPointerHover: (e) =>
            _game.setMouseScreen(e.localPosition.dx, e.localPosition.dy),
        onPointerMove: (e) =>
            _game.setMouseScreen(e.localPosition.dx, e.localPosition.dy),
        onPointerDown: (e) {
          if (_stats.statsPanelOpen.value) return;
          _game.setMouseScreen(e.localPosition.dx, e.localPosition.dy);
          _game.setFiring(true);
        },
        onPointerUp: (_) => _game.setFiring(false),
        onPointerCancel: (_) => _game.setFiring(false),
        child: MouseRegion(
          cursor: SystemMouseCursors.none,
          child: Stack(
            children: [
              GameWidget(game: _game, autofocus: true),
              Hud(stats: _stats, onLeave: _leave),
            ],
          ),
        ),
      ),
    );
  }
}
