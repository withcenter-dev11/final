/// Observable game state the Flutter HUD binds to. The [ArenaGame] pushes
/// updates into these notifiers; widgets rebuild reactively.
library;

import 'package:flutter/foundation.dart';

import '../net/protocol.dart';

class KillFeedEntry {
  KillFeedEntry(this.killer, this.victim, this.self);
  final String killer;
  final String victim;
  final bool self; // involves the local player
}

/// Fired when the local player eliminates someone — drives the kill banner.
class KillBanner {
  KillBanner(this.victim, this.streak, this.seq);
  final String victim;
  final int streak;
  final int seq; // monotonically increasing so identical kills still notify
}

/// A hit taken by the local player — drives the directional damage indicator.
class DamagePing {
  DamagePing(this.direction, this.seq);

  /// Projected screen angle from the local player toward the shooter.
  final double direction;
  final int seq;
}

class SystemNotice {
  SystemNotice(this.text, this.good, this.seq);
  final String text;
  final bool good;
  final int seq;
}

class GameStats {
  void Function(String key)? onSpendAttribute;

  void spendAttribute(String key) => onSpendAttribute?.call(key);
  final ValueNotifier<int> hp = ValueNotifier(GameConfig.maxHp);
  final ValueNotifier<int> maxHp = ValueNotifier(GameConfig.maxHp);
  final ValueNotifier<int> ammo = ValueNotifier(GameConfig.magazine);
  final ValueNotifier<bool> reloading = ValueNotifier(false);
  final ValueNotifier<bool> alive = ValueNotifier(true);
  final ValueNotifier<double> respawnIn = ValueNotifier(0);
  final ValueNotifier<int> kills = ValueNotifier(0);
  final ValueNotifier<int> deaths = ValueNotifier(0);
  final ValueNotifier<int> playersOnline = ValueNotifier(1);
  final ValueNotifier<String?> playerId = ValueNotifier(null);
  final ValueNotifier<List<LeaderboardRow>> leaderboard = ValueNotifier([]);

  // Progression (server-authoritative, persistent per player name).
  final ValueNotifier<int> xp = ValueNotifier(0);
  final ValueNotifier<int> level = ValueNotifier(1);

  /// Total XP required for the next level (the bar's right edge).
  final ValueNotifier<int> xpNext = ValueNotifier(Progression.xpForLevel(2));

  /// Bumps on every level-up so the HUD can celebrate.
  final ValueNotifier<int> levelUp = ValueNotifier(0);

  // Attribute points (server-authoritative; see Attrs in the protocol).
  final ValueNotifier<Attrs> attrs = ValueNotifier(Attrs());
  final ValueNotifier<int> attrPoints = ValueNotifier(0);

  /// The C-key character sheet; while open the trigger is safetied so
  /// clicking [+] buttons never fires the gun.
  final ValueNotifier<bool> statsPanelOpen = ValueNotifier(false);

  // Stamina — client-simulated sprint fuel (movement is client-predicted);
  // the pool size comes from the END attribute.
  final ValueNotifier<double> stamina = ValueNotifier(GameConfig.maxStamina);
  final ValueNotifier<double> maxStamina = ValueNotifier(GameConfig.maxStamina);

  // Persistent economy and the first inventory item.
  final ValueNotifier<int> gold = ValueNotifier(0);
  final ValueNotifier<int> potions = ValueNotifier(0);
  final ValueNotifier<double> potionCooldown = ValueNotifier(0);
  final ValueNotifier<SystemNotice?> systemNotice = ValueNotifier(null);

  /// Display name of the zone the local player is currently in.
  final ValueNotifier<String> zoneName = ValueNotifier('');

  // Feel/feedback events.
  final ValueNotifier<int> hitMarker = ValueNotifier(
    0,
  ); // bump = my shot landed
  final ValueNotifier<KillBanner?> killBanner = ValueNotifier(null);
  final ValueNotifier<DamagePing?> damagePing = ValueNotifier(null);
  final ValueNotifier<int> streak = ValueNotifier(0);
  final ValueNotifier<int> ping = ValueNotifier(0); // rtt ms

  /// 'connecting' | 'connected' | 'reconnecting' | 'error' | 'closed'
  final ValueNotifier<String> connection = ValueNotifier('connecting');
  final ValueNotifier<String?> connectionError = ValueNotifier(null);

  final ValueNotifier<List<KillFeedEntry>> killFeed = ValueNotifier([]);

  int _seq = 0;

  void pushKill(KillFeedEntry e) {
    final next = [...killFeed.value, e];
    if (next.length > 5) next.removeAt(0);
    killFeed.value = next;
  }

  void bumpHitMarker() => hitMarker.value++;

  void pushKillBanner(String victim, int streakCount) =>
      killBanner.value = KillBanner(victim, streakCount, ++_seq);

  void pushDamagePing(double direction) =>
      damagePing.value = DamagePing(direction, ++_seq);

  void bumpLevelUp() => levelUp.value++;

  void pushNotice(String text, {bool good = true}) =>
      systemNotice.value = SystemNotice(text, good, ++_seq);

  void dispose() {
    for (final n in <ChangeNotifier>[
      hp,
      maxHp,
      ammo,
      reloading,
      alive,
      respawnIn,
      kills,
      deaths,
      playersOnline,
      playerId,
      leaderboard,
      xp,
      level,
      xpNext,
      levelUp,
      attrs,
      attrPoints,
      statsPanelOpen,
      stamina,
      maxStamina,
      gold,
      potions,
      potionCooldown,
      systemNotice,
      zoneName,
      hitMarker,
      killBanner,
      damagePing,
      streak,
      ping,
      connection,
      connectionError,
      killFeed,
    ]) {
      n.dispose();
    }
  }
}
