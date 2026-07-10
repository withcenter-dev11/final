/// Central colour palette so every component reads from one place.
library;

import 'dart:ui';

class Palette {
  Palette._();

  // Arena / world.
  static const Color floor = Color(0xFF1B2030);
  static const Color floorAlt = Color(0xFF212739);
  static const Color grid = Color(0x22364B6E);
  static const Color border = Color(0xFF3A4550);
  static const Color wallTop = Color(0xFF39435F);
  static const Color wallFront = Color(0xFF232B40);
  static const Color wallEdge = Color(0xFF4C5A7F);

  // Effects.
  static const Color muzzle = Color(0xFFFFE39A);
  static const Color muzzleCore = Color(0xFFFFFFFF);
  static const Color muzzleOrange = Color(0xFFFF9330);
  static const Color muzzleEmber = Color(0xFFFF5A1F);
  static const Color tracer = Color(0xFFFFF2B0);
  static const Color spark = Color(0xFFFFC24D);
  static const Color blood = Color(0xFFE8434F);
  static const Color shadow = Color(0x66000000);

  /// Distinct team/player tints (index = PlayerState.color).
  static const List<Color> players = [
    Color(0xFF4FC3F7), // cyan
    Color(0xFFFF7043), // orange
    Color(0xFF9CCC65), // green
    Color(0xFFBA68C8), // purple
    Color(0xFFFFD54F), // amber
    Color(0xFFF06292), // pink
  ];

  static Color playerColor(int i) => players[i % players.length];
}
