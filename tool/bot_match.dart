/// Automated playtest: N bots fight through the REAL server for a while and
/// the harness prints balance stats — accuracy, time-to-kill, kills/minute —
/// so tuning decisions come from data instead of guesses.
///
///   dart run tool/bot_match.dart [--bots 4] [--seconds 30]
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:gun_arena/net/protocol.dart';
import 'package:gun_arena/net/sim.dart';
import 'package:gun_arena/server/game_server.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

final math.Random _rng = math.Random(7);

class Bot {
  Bot(this.name, this.channel, {this.observer}) {
    channel.stream.listen(_onData);
  }

  final String name;
  final WebSocketChannel channel;

  /// Optional tap on every decoded message — the harness wires this on ONE
  /// bot to collect global stats (every event is broadcast to everyone).
  final void Function(Map<String, dynamic> m)? observer;
  String? id;

  // World knowledge from snapshots.
  final Map<String, PlayerState> world = {};
  double x = 0, y = 0;
  bool alive = true;

  // Wandering.
  double wx = 0, wy = 0; // waypoint

  // Weapon.
  double cooldown = 0;
  int shots = 0;

  void _onData(dynamic data) {
    if (data is! String) return;
    final m = decodeMsg(data);
    observer?.call(m);
    switch (m['t']) {
      case MsgType.welcome:
        id = m['id'] as String;
        final s = m['spawn'] as Map<String, dynamic>;
        x = (s['x'] as num).toDouble();
        y = (s['y'] as num).toDouble();
        _newWaypoint();
        break;
      case MsgType.snapshot:
        for (final p in (m['players'] as List)) {
          final ps = PlayerState.fromJson(p as Map<String, dynamic>);
          world[ps.id] = ps;
          if (ps.id == id) {
            alive = ps.alive;
            // Mirror the real client's reconciliation: if server-side
            // validation vetoed our movement, adopt the server position.
            final dx = ps.x - x, dy = ps.y - y;
            if (dx * dx + dy * dy > reconcileDistance * reconcileDistance) {
              x = ps.x;
              y = ps.y;
              _newWaypoint();
            }
          }
        }
        break;
      case MsgType.respawn:
        if (m['id'] == id) {
          x = (m['x'] as num).toDouble();
          y = (m['y'] as num).toDouble();
          alive = true;
          _newWaypoint();
        }
        break;
    }
  }

  void _newWaypoint() {
    wx = 60 + _rng.nextDouble() * (GameConfig.worldW - 120);
    wy = 60 + _rng.nextDouble() * (GameConfig.worldH - 120);
  }

  /// One AI step. [dt] in seconds.
  void tick(double dt) {
    if (id == null || !alive) return;
    cooldown = math.max(0, cooldown - dt);

    // Move toward the waypoint; re-roll it on arrival or occasionally.
    final ddx = wx - x, ddy = wy - y;
    final dist = math.sqrt(ddx * ddx + ddy * ddy);
    if (dist < 40 || _rng.nextDouble() < 0.005) _newWaypoint();
    final speed = GameConfig.moveSpeed;
    if (dist > 1) {
      // Same wall collision as the real client, so the bots' positions stay
      // valid under server-side movement validation.
      final next = movePlayer(
        x,
        y,
        x + ddx / dist * speed * dt,
        y + ddy / dist * speed * dt,
      );
      // Pinned against cover: pick somewhere else instead of grinding.
      if ((next.x - x).abs() + (next.y - y).abs() < speed * dt * 0.25) {
        _newWaypoint();
      }
      x = next.x;
      y = next.y;
    }

    // Acquire the nearest living enemy.
    PlayerState? target;
    var bestD = double.infinity;
    for (final p in world.values) {
      if (p.id == id || !p.alive) continue;
      final d = (p.x - x) * (p.x - x) + (p.y - y) * (p.y - y);
      if (d < bestD) {
        bestD = d;
        target = p;
      }
    }

    var aim = 0.0;
    if (target != null) {
      aim = math.atan2(target.y - y, target.x - x);
      // Engage when inside 70% of weapon range, with human-ish aim error.
      if (bestD < math.pow(GameConfig.bulletRange * 0.7, 2) && cooldown <= 0) {
        final err = (_rng.nextDouble() - 0.5) * 0.12;
        channel.sink.add(encodeMsg(fireMsg(x: x, y: y, angle: aim + err)));
        shots++;
        cooldown = GameConfig.fireCooldown;
      }
    }

    channel.sink.add(
      encodeMsg(inputMsg(x: x, y: y, aim: aim, moving: true, running: false)),
    );
  }
}

Future<void> main(List<String> args) async {
  var botCount = 4;
  var seconds = 30;
  for (var i = 0; i < args.length - 1; i++) {
    if (args[i] == '--bots') botCount = int.tryParse(args[i + 1]) ?? botCount;
    if (args[i] == '--seconds') seconds = int.tryParse(args[i + 1]) ?? seconds;
  }

  final server = GameServer();
  await server.start(0, log: false);
  final url = 'ws://localhost:${server.port}';
  stdout.writeln('▶ bot match: $botCount bots, ${seconds}s, $url\n');

  // Global observers for stats.
  final kills = <String, int>{};
  final deaths = <String, int>{};
  var totalHits = 0;
  var totalKills = 0;
  final firstHitAt =
      <String, double>{}; // victim -> time of first hit since spawn
  final ttks = <double>[];
  var clock = 0.0;

  // Global stats observer, wired onto the FIRST bot only (server events are
  // broadcast, so one tap sees everything).
  // Mob claw swipes reuse the player hit/kill messages ('m…' attacker ids);
  // they must not pollute the PvP accuracy/TTK numbers this tool exists for.
  bool isMob(String id) => id.startsWith('m');

  void observe(Map<String, dynamic> m) {
    switch (m['t']) {
      case MsgType.hit:
        if (isMob(m['by'] as String)) break;
        totalHits++;
        final victim = m['target'] as String;
        firstHitAt.putIfAbsent(victim, () => clock);
        break;
      case MsgType.kill:
        final by = m['by'] as String;
        final victim = m['target'] as String;
        if (isMob(by)) {
          firstHitAt.remove(victim); // don't credit a bot TTK for a claw kill
          break;
        }
        totalKills++;
        kills[by] = (kills[by] ?? 0) + 1;
        deaths[victim] = (deaths[victim] ?? 0) + 1;
        final t0 = firstHitAt.remove(victim);
        if (t0 != null) ttks.add(clock - t0);
        break;
      case MsgType.respawn:
        firstHitAt.remove(m['id']);
        break;
    }
  }

  final bots = <Bot>[];
  for (var i = 0; i < botCount; i++) {
    final ch = WebSocketChannel.connect(Uri.parse(url));
    await ch.ready;
    final bot = Bot('Bot-${i + 1}', ch, observer: i == 0 ? observe : null);
    ch.sink.add(encodeMsg(joinMsg(bot.name)));
    bots.add(bot);
  }

  // Drive the bots at 20 Hz.
  const dt = 0.05;
  final done = Completer<void>();
  Timer.periodic(const Duration(milliseconds: 50), (t) {
    clock += dt;
    for (final b in bots) {
      b.tick(dt);
    }
    if (clock >= seconds) {
      t.cancel();
      done.complete();
    }
  });
  await done.future;

  // ---- Report -----------------------------------------------------------------
  final totalShots = bots.fold<int>(0, (s, b) => s + b.shots);
  final accuracy = totalShots == 0 ? 0.0 : totalHits / totalShots * 100;
  final avgTtk = ttks.isEmpty
      ? 0.0
      : ttks.reduce((a, b) => a + b) / ttks.length;
  final kpm = totalKills / (seconds / 60);

  stdout.writeln('── results ──────────────────────────────────');
  stdout.writeln('  duration            ${seconds}s');
  stdout.writeln('  shots fired         $totalShots');
  stdout.writeln(
    '  shots landed        $totalHits  '
    '(${accuracy.toStringAsFixed(1)}% accuracy)',
  );
  stdout.writeln(
    '  kills               $totalKills  '
    '(${kpm.toStringAsFixed(1)} kills/min)',
  );
  stdout.writeln(
    '  avg time-to-kill    ${avgTtk.toStringAsFixed(2)}s '
    '(first hit → death)',
  );
  stdout.writeln('  per bot:');
  for (final b in bots) {
    final k = kills[b.id] ?? 0;
    final d = deaths[b.id] ?? 0;
    stdout.writeln(
      '    ${b.name.padRight(8)} ${b.shots.toString().padLeft(4)} shots'
      '  $k K / $d D',
    );
  }
  stdout.writeln('─────────────────────────────────────────────');
  stdout.writeln(
    '\nRules of thumb: accuracy 15–35%, TTK 1.5–4s at this pace feels',
  );
  stdout.writeln('fair for an arena shooter. Tune GameConfig (damage, spread,');
  stdout.writeln('fireCooldown, moveSpeed) and re-run.');

  // Tidy up.
  for (final b in bots) {
    await b.channel.sink.close();
  }
  await server.stop();
  exit(0);
}
