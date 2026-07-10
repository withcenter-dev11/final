/// Thin client-side WebSocket wrapper around the shared [protocol].
///
/// It hides `web_socket_channel` behind a set of typed callbacks the game
/// wires up, and throttles outbound input so we never spam the server.
library;

import 'dart:async';

import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:web_socket_channel/status.dart' as ws_status;

import 'protocol.dart';
import 'zones.dart';

class NetClient {
  WebSocketChannel? _channel;
  StreamSubscription? _sub;
  String? myId;
  bool _connected = false;

  bool get connected => _connected;

  // Callbacks — the game assigns these before/right after connecting.
  void Function(
    String myId,
    ZoneMap map,
    double spawnX,
    double spawnY,
    List<PlayerState> players,
    int xp,
    int level,
    int xpNext,
  )?
  onWelcome;
  void Function(
    List<PlayerState> players,
    List<MobState> mobs,
    List<LeaderboardRow> leaderboard,
    int online,
  )?
  onSnapshot;
  void Function(String id, double x, double y, double angle)? onFire;
  void Function(String target, String by, int dmg, int hp, double x, double y)?
  onHit;

  /// Names ride along so kill feeds work even for entities outside the
  /// local area of interest.
  void Function(String target, String by, String targetName, String byName)?
  onKill;
  void Function(
    String id,
    String by,
    int dmg,
    int hp,
    double x,
    double y,
    HitZone zone,
  )?
  onMobHit;
  void Function(String id, String by)? onMobKill;
  void Function(String id, double x, double y, int hp)? onRespawn;
  void Function(String id)? onLeave;
  void Function(Object? error)? onDisconnected;
  void Function(int rttMs)? onPong;
  void Function(
    int gain,
    int xp,
    int level,
    int xpNext,
    int maxHp,
    int attrPoints,
    bool leveledUp,
  )?
  onXpGain;
  void Function(int gold, int potions, int maxHp)? onInventory;

  /// Attribute allocation state: fired on welcome (seed) and after every
  /// spend attempt. [hp] is null when the message carries no health update.
  void Function(
    bool ok,
    String? reason,
    Attrs attrs,
    int unspent,
    int maxHp,
    int? hp,
  )?
  onAttrs;
  void Function(
    int goldGain,
    int gold,
    int potionGain,
    int potions,
    double? x,
    double? y,
  )?
  onLoot;
  void Function(
    bool ok,
    String? reason,
    int healed,
    int hp,
    int maxHp,
    int potions,
    int gold,
    double cooldown,
  )?
  onPotion;
  void Function(String text, bool good)? onNotice;
  void Function(bool ok, String? reason, int gold, int potions)? onPurchase;
  void Function(ZoneMap map, double x, double y, List<PlayerState> players)?
  onZoneChange;

  Future<void> connect(
    String url,
    String name, {
    String character = Characters.fallback,
  }) async {
    // Reconnect-safe: tear down any previous session first.
    await _sub?.cancel();
    _sub = null;
    _connected = false;
    final uri = Uri.parse(url);
    _channel = WebSocketChannel.connect(uri);
    // Surfaces a handshake failure instead of hanging forever.
    await _channel!.ready.timeout(const Duration(seconds: 6));
    _connected = true;
    _sub = _channel!.stream.listen(
      _onData,
      onDone: () => _handleClosed(null),
      onError: (e) => _handleClosed(e),
      cancelOnError: true,
    );
    _send(joinMsg(name, character: character));
  }

  void _onData(dynamic data) {
    if (data is! String) return;
    final Map<String, dynamic> m;
    try {
      m = decodeMsg(data);
    } catch (_) {
      return;
    }
    switch (m['t']) {
      case MsgType.welcome:
        myId = m['id'] as String;
        final spawn = m['spawn'] as Map<String, dynamic>;
        final players = (m['players'] as List)
            .map((p) => PlayerState.fromJson(p as Map<String, dynamic>))
            .toList();
        final map = m['map'] != null
            ? ZoneMap.fromJson(m['map'] as Map<String, dynamic>)
            : ZoneMap.arena;
        onWelcome?.call(
          myId!,
          map,
          (spawn['x'] as num).toDouble(),
          (spawn['y'] as num).toDouble(),
          players,
          (m['xp'] as num?)?.toInt() ?? 0,
          (m['lv'] as num?)?.toInt() ?? 1,
          (m['nx'] as num?)?.toInt() ?? Progression.xpForLevel(2),
        );
        onInventory?.call(
          (m['gold'] as num?)?.toInt() ?? 0,
          (m['pc'] as num?)?.toInt() ?? 0,
          (m['mh'] as num?)?.toInt() ?? GameConfig.maxHp,
        );
        onAttrs?.call(
          true,
          null,
          Attrs.fromJson(m['at'] as Map<String, dynamic>?),
          (m['ap'] as num?)?.toInt() ?? 0,
          (m['mh'] as num?)?.toInt() ?? GameConfig.maxHp,
          null,
        );
        break;
      case MsgType.snapshot:
        final players = (m['players'] as List)
            .map((p) => PlayerState.fromJson(p as Map<String, dynamic>))
            .toList();
        final mobs = ((m['mobs'] as List?) ?? [])
            .map((p) => MobState.fromJson(p as Map<String, dynamic>))
            .toList();
        final leaderboard = ((m['lb'] as List?) ?? [])
            .map((p) => LeaderboardRow.fromJson(p as Map<String, dynamic>))
            .toList();
        onSnapshot?.call(
          players,
          mobs,
          leaderboard,
          (m['on'] as num?)?.toInt() ?? players.length,
        );
        break;
      case MsgType.xpGain:
        onXpGain?.call(
          (m['g'] as num?)?.toInt() ?? 0,
          (m['xp'] as num?)?.toInt() ?? 0,
          (m['lv'] as num?)?.toInt() ?? 1,
          (m['nx'] as num?)?.toInt() ?? 0,
          (m['mh'] as num?)?.toInt() ??
              Progression.maxHpForLevel((m['lv'] as num?)?.toInt() ?? 1),
          (m['ap'] as num?)?.toInt() ?? 0,
          (m['lu'] ?? 0) == 1,
        );
        break;
      case MsgType.attrs:
        onAttrs?.call(
          (m['ok'] ?? 0) == 1,
          m['why'] as String?,
          Attrs.fromJson(m['at'] as Map<String, dynamic>?),
          (m['ap'] as num?)?.toInt() ?? 0,
          (m['mh'] as num?)?.toInt() ?? GameConfig.maxHp,
          (m['hp'] as num?)?.toInt(),
        );
        break;
      case MsgType.loot:
        onLoot?.call(
          (m['gg'] as num?)?.toInt() ?? 0,
          (m['gold'] as num?)?.toInt() ?? 0,
          (m['pg'] as num?)?.toInt() ?? 0,
          (m['pc'] as num?)?.toInt() ?? 0,
          (m['x'] as num?)?.toDouble(),
          (m['y'] as num?)?.toDouble(),
        );
        break;
      case MsgType.potion:
        onPotion?.call(
          (m['ok'] ?? 0) == 1,
          m['why'] as String?,
          (m['heal'] as num?)?.toInt() ?? 0,
          (m['hp'] as num?)?.toInt() ?? 0,
          (m['mh'] as num?)?.toInt() ?? GameConfig.maxHp,
          (m['pc'] as num?)?.toInt() ?? 0,
          (m['gold'] as num?)?.toInt() ?? 0,
          (m['cd'] as num?)?.toDouble() ?? 0,
        );
        break;
      case MsgType.notice:
        onNotice?.call((m['text'] ?? '') as String, (m['ok'] ?? 1) == 1);
        break;
      case MsgType.zoneChange:
        onZoneChange?.call(
          ZoneMap.fromJson(m['map'] as Map<String, dynamic>),
          (m['x'] as num).toDouble(),
          (m['y'] as num).toDouble(),
          ((m['players'] as List?) ?? [])
              .map((p) => PlayerState.fromJson(p as Map<String, dynamic>))
              .toList(),
        );
        break;
      case MsgType.purchase:
        onPurchase?.call(
          (m['ok'] ?? 0) == 1,
          m['why'] as String?,
          (m['gold'] as num?)?.toInt() ?? 0,
          (m['pc'] as num?)?.toInt() ?? 0,
        );
        break;
      case MsgType.pong:
        final ts = (m['ts'] as num?)?.toInt();
        if (ts != null) {
          onPong?.call(DateTime.now().millisecondsSinceEpoch - ts);
        }
        break;
      case MsgType.fire:
        onFire?.call(
          m['id'] as String,
          (m['x'] as num).toDouble(),
          (m['y'] as num).toDouble(),
          (m['a'] as num).toDouble(),
        );
        break;
      case MsgType.hit:
        onHit?.call(
          m['target'] as String,
          m['by'] as String,
          (m['dmg'] as num).toInt(),
          (m['hp'] as num).toInt(),
          (m['x'] as num).toDouble(),
          (m['y'] as num).toDouble(),
        );
        break;
      case MsgType.kill:
        onKill?.call(
          m['target'] as String,
          m['by'] as String,
          (m['tn'] ?? '') as String,
          (m['bn'] ?? '') as String,
        );
        break;
      case MsgType.mobHit:
        onMobHit?.call(
          m['id'] as String,
          m['by'] as String,
          (m['dmg'] as num).toInt(),
          (m['hp'] as num).toInt(),
          (m['x'] as num).toDouble(),
          (m['y'] as num).toDouble(),
          HitZone.fromCode(m['z'] as String?),
        );
        break;
      case MsgType.mobKill:
        onMobKill?.call(m['id'] as String, m['by'] as String);
        break;
      case MsgType.respawn:
        onRespawn?.call(
          m['id'] as String,
          (m['x'] as num).toDouble(),
          (m['y'] as num).toDouble(),
          (m['hp'] as num).toInt(),
        );
        break;
      case MsgType.leave:
        onLeave?.call(m['id'] as String);
        break;
    }
  }

  // Rate-limit outbound movement/aim updates to the tick rate.
  DateTime _lastInput = DateTime.fromMillisecondsSinceEpoch(0);
  static final Duration _inputEvery = Duration(
    milliseconds: (1000 / GameConfig.tickRateHz).round(),
  );

  void sendInput({
    required double x,
    required double y,
    required double aim,
    required bool moving,
    required bool running,
    DateTime? now,
  }) {
    if (!_connected) return;
    final t = now ?? DateTime.now();
    if (t.difference(_lastInput) < _inputEvery) return;
    _lastInput = t;
    _send(inputMsg(x: x, y: y, aim: aim, moving: moving, running: running));
  }

  void sendFire(
    double x,
    double y,
    double angle, {
    double? aimX,
    double? aimY,
  }) {
    if (!_connected) return;
    _send(fireMsg(x: x, y: y, angle: angle, aimX: aimX, aimY: aimY));
  }

  void usePotion() {
    if (!_connected) return;
    _send(usePotionMsg());
  }

  void buyPotion() {
    if (!_connected) return;
    _send(buyPotionMsg());
  }

  /// Propose allocating one attribute point; the server answers with an
  /// attrs message either way (see [onAttrs]).
  void spendAttr(String key) {
    if (!_connected) return;
    _send(spendAttrMsg(key));
  }

  void sendPing() {
    if (!_connected) return;
    _send(pingMsg(DateTime.now().millisecondsSinceEpoch));
  }

  void _send(Map<String, dynamic> m) {
    try {
      _channel?.sink.add(encodeMsg(m));
    } catch (_) {
      /* sink closed */
    }
  }

  void _handleClosed(Object? error) {
    if (!_connected) return;
    _connected = false;
    onDisconnected?.call(error);
  }

  Future<void> dispose() async {
    _connected = false;
    await _sub?.cancel();
    try {
      // Must be normalClosure: the web_socket adapter only permits close
      // codes 1000 and 3000-4999, and rejects goingAway (1001) with a throw.
      await _channel?.sink.close(ws_status.normalClosure);
    } catch (_) {}
    _channel = null;
  }
}
