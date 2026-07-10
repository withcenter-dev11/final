/// Landing / lobby screen: pick a callsign and a server, then deploy.
library;

import 'dart:math' as math;

// `hide Characters`: material's grapheme-cluster type would collide with the
// protocol's character roster.
import 'package:flutter/material.dart' hide Characters;

import '../net/protocol.dart';
import 'character_select.dart';
import 'game_screen.dart';

class MenuScreen extends StatefulWidget {
  const MenuScreen({super.key});

  @override
  State<MenuScreen> createState() => _MenuScreenState();
}

class _MenuScreenState extends State<MenuScreen> {
  late final TextEditingController _name = TextEditingController(
    text: 'Recruit-${math.Random().nextInt(9000) + 1000}',
  );
  final TextEditingController _server = TextEditingController(
    text: 'ws://localhost:8080',
  );

  /// Operator skin picked in the selector below; rides the join message.
  String _character = Characters.fallback;

  /// Headless-verification hook: build with `--dart-define=AUTOJOIN=true` to
  /// deploy straight into the arena with the prefilled callsign/server.
  static const bool _autoJoin = bool.fromEnvironment('AUTOJOIN');

  @override
  void initState() {
    super.initState();
    if (_autoJoin) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _deploy());
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _server.dispose();
    super.dispose();
  }

  void _deploy() {
    final name = _name.text.trim().isEmpty ? 'Recruit' : _name.text.trim();
    final url = _server.text.trim().isEmpty
        ? 'ws://localhost:8080'
        : _server.text.trim();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            GameScreen(playerName: name, serverUrl: url, character: _character),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment.center,
            radius: 1.1,
            colors: [Color(0xFF1A2033), Color(0xFF0A0C12)],
          ),
        ),
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Emblem.
                  Container(
                    width: 82,
                    height: 82,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: const LinearGradient(
                        colors: [Color(0xFFFF7043), Color(0xFFFFC24D)],
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFFFF7043).withValues(alpha: 0.5),
                          blurRadius: 30,
                          spreadRadius: 2,
                        ),
                      ],
                    ),
                    child: const Icon(
                      Icons.gps_fixed,
                      color: Colors.white,
                      size: 40,
                    ),
                  ),
                  const SizedBox(height: 22),
                  const Text(
                    'GUN ARENA',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 44,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 6,
                      height: 1,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    '2.5D  MULTIPLAYER  GUNFIGHT',
                    style: TextStyle(
                      color: Color(0xFF7FA6C9),
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 4,
                    ),
                  ),
                  const SizedBox(height: 36),

                  // Pick your operator before deploying.
                  CharacterSelect(
                    selected: _character,
                    onSelect: (id) => setState(() => _character = id),
                  ),
                  const SizedBox(height: 20),

                  _field(
                    controller: _name,
                    label: 'CALLSIGN',
                    icon: Icons.badge_outlined,
                    maxLength: 16,
                  ),
                  const SizedBox(height: 16),
                  _field(
                    controller: _server,
                    label: 'SERVER',
                    icon: Icons.dns_outlined,
                    onSubmitted: (_) => _deploy(),
                  ),
                  const SizedBox(height: 28),

                  SizedBox(
                    width: double.infinity,
                    height: 56,
                    child: ElevatedButton(
                      onPressed: _deploy,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFFF7043),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        elevation: 8,
                      ),
                      child: const Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.play_arrow_rounded, size: 26),
                          SizedBox(width: 8),
                          Text(
                            'DEPLOY',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 2,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0x33000000),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0x1AFFFFFF)),
                    ),
                    child: const Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.terminal,
                          size: 16,
                          color: Color(0xFF7FA6C9),
                        ),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Start the game server first:\n'
                            'dart run bin/server.dart\n\n'
                            'Open more windows (or devices) with the same '
                            'server to fight together.',
                            style: TextStyle(
                              color: Color(0x99CFE0F0),
                              fontSize: 12,
                              height: 1.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    int? maxLength,
    ValueChanged<String>? onSubmitted,
  }) {
    return TextField(
      controller: controller,
      maxLength: maxLength,
      onSubmitted: onSubmitted,
      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
      decoration: InputDecoration(
        counterText: '',
        labelText: label,
        labelStyle: const TextStyle(color: Color(0xFF7FA6C9), letterSpacing: 2),
        prefixIcon: Icon(icon, color: const Color(0xFF7FA6C9)),
        filled: true,
        fillColor: const Color(0x33101826),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Color(0x33FFFFFF)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Color(0xFFFF7043), width: 2),
        ),
      ),
    );
  }
}
