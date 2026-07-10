/// Tactical combat HUD drawn over the arena.
///
/// The layout keeps the center of the battlefield clear: zone information
/// sits at the top, vitals and weapon state anchor the lower corners, and
/// short-lived combat feedback is allowed near the reticle.
library;

import 'package:flutter/material.dart';

import '../game/game_stats.dart';
import '../net/protocol.dart';

class Hud extends StatelessWidget {
  const Hud({super.key, required this.stats, required this.onLeave});

  final GameStats stats;
  final VoidCallback onLeave;

  @override
  Widget build(BuildContext context) {
    // GameScreen places the HUD as a non-positioned child of a Stack, whose
    // default fit is loose. Expand explicitly so edge-anchored panels use the
    // viewport instead of shrink-wrapping around positioned children.
    return SizedBox.expand(
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact =
                constraints.maxWidth < 900 || constraints.maxHeight < 620;
            final showControls = constraints.maxWidth >= 980;
            final edge = compact ? 10.0 : 18.0;
            return Stack(
              children: [
                // Full-screen feedback stays below every information panel.
                _DamageVignette(stats: stats),
                _DamageDirection(stats: stats),
                _Crosshair(stats: stats),

                Positioned(
                  top: edge,
                  left: edge,
                  child: _ScorePanel(stats: stats, compact: compact),
                ),
                Positioned(
                  top: edge,
                  left: 0,
                  right: 0,
                  child: Column(
                    children: [
                      _ZoneTag(stats: stats),
                      const SizedBox(height: 10),
                      _KillBannerWidget(stats: stats),
                      _LevelUpBanner(stats: stats),
                      _SystemNoticeBanner(stats: stats),
                    ],
                  ),
                ),
                Positioned(
                  top: edge,
                  right: edge,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      _LeaveButton(onLeave: onLeave, compact: compact),
                      const SizedBox(height: 10),
                      _KillFeed(stats: stats, compact: compact),
                    ],
                  ),
                ),
                Positioned(
                  bottom: edge,
                  left: edge,
                  child: _HealthPanel(stats: stats, compact: compact),
                ),
                Positioned(
                  bottom: edge,
                  right: edge,
                  child: _AmmoPanel(stats: stats, compact: compact),
                ),
                if (showControls)
                  const Positioned(
                    bottom: 16,
                    left: 0,
                    right: 0,
                    child: Center(child: _ControlsHint()),
                  ),

                _RespawnOverlay(stats: stats),
                _StatsPanel(stats: stats),
                _ConnectionOverlay(stats: stats),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _Crosshair extends StatefulWidget {
  const _Crosshair({required this.stats});
  final GameStats stats;
  @override
  State<_Crosshair> createState() => _CrosshairState();
}

class _CrosshairState extends State<_Crosshair>
    with SingleTickerProviderStateMixin {
  Offset _pos = Offset.zero;
  late final AnimationController _marker = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );

  @override
  void initState() {
    super.initState();
    widget.stats.hitMarker.addListener(_onHit);
  }

  void _onHit() => _marker.forward(from: 0);

  @override
  void dispose() {
    widget.stats.hitMarker.removeListener(_onHit);
    _marker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: MouseRegion(
        opaque: false,
        cursor: SystemMouseCursors.none,
        onHover: (e) => setState(() => _pos = e.localPosition),
        child: AnimatedBuilder(
          animation: _marker,
          builder: (_, _) => CustomPaint(
            painter: _CrosshairPainter(
              _pos,
              // 1 -> 0 while the hitmarker plays; 0 when idle.
              _marker.isAnimating ? 1 - _marker.value : 0,
            ),
          ),
        ),
      ),
    );
  }
}

class _CrosshairPainter extends CustomPainter {
  _CrosshairPainter(this.pos, this.marker);
  final Offset pos;
  final double marker; // hitmarker intensity 0..1

  @override
  void paint(Canvas canvas, Size size) {
    if (pos == Offset.zero) return;
    final ring = Paint()
      ..color = const Color(0x66E8F1E8)
      ..strokeWidth = 1
      ..style = PaintingStyle.stroke;
    canvas.drawCircle(pos, 9, ring);
    const g = 5.0, l = 7.0;
    final line = Paint()
      ..color = const Color(0xFFE8F1E8)
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.square;
    canvas.drawLine(pos.translate(-g - l, 0), pos.translate(-g, 0), line);
    canvas.drawLine(pos.translate(g, 0), pos.translate(g + l, 0), line);
    canvas.drawLine(pos.translate(0, -g - l), pos.translate(0, -g), line);
    canvas.drawLine(pos.translate(0, g), pos.translate(0, g + l), line);
    canvas.drawCircle(pos, 1.5, Paint()..color = const Color(0xFFFFB84D));

    // Four small range-finder corners make the reticle readable over bright
    // terrain without turning it into a large opaque graphic.
    final brackets = Paint()
      ..color = const Color(0x88FFB84D)
      ..strokeWidth = 1;
    const r0 = 15.0, r1 = 18.0;
    canvas.drawLine(pos.translate(-r1, -r0), pos.translate(-r0, -r0), brackets);
    canvas.drawLine(pos.translate(r0, -r0), pos.translate(r1, -r0), brackets);
    canvas.drawLine(pos.translate(-r1, r0), pos.translate(-r0, r0), brackets);
    canvas.drawLine(pos.translate(r0, r0), pos.translate(r1, r0), brackets);

    // Hitmarker: an expanding X of four diagonal ticks that fades out.
    if (marker > 0) {
      final m = Paint()
        ..color = Color.fromRGBO(255, 255, 255, marker)
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round;
      final hitInner = 7.0 + (1 - marker) * 6; // expands as it fades
      final hitOuter = hitInner + 7;
      for (final sx in [-1.0, 1.0]) {
        for (final sy in [-1.0, 1.0]) {
          canvas.drawLine(
            pos.translate(sx * hitInner, sy * hitInner),
            pos.translate(sx * hitOuter, sy * hitOuter),
            m,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_CrosshairPainter old) =>
      old.pos != pos || old.marker != marker;
}

class _ZoneTag extends StatelessWidget {
  const _ZoneTag({required this.stats});
  final GameStats stats;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String>(
      valueListenable: stats.zoneName,
      builder: (_, zone, _) {
        if (zone.isEmpty) return const SizedBox.shrink();
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
          decoration: BoxDecoration(
            color: const Color(0xC70A0D0F),
            border: Border.all(color: _HudTone.line),
            borderRadius: BorderRadius.circular(2),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.location_on_outlined,
                size: 10,
                color: _HudTone.cyan,
              ),
              const SizedBox(width: 5),
              Text(
                'SECTOR // ${zone.toUpperCase()}',
                style: const TextStyle(
                  color: _HudTone.muted,
                  fontSize: 8,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.2,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// "ELIMINATED `<name>`" banner with the current streak; slides in on every
/// kill by the local player and fades out after ~2 seconds.
class _KillBannerWidget extends StatefulWidget {
  const _KillBannerWidget({required this.stats});
  final GameStats stats;
  @override
  State<_KillBannerWidget> createState() => _KillBannerWidgetState();
}

class _KillBannerWidgetState extends State<_KillBannerWidget>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2200),
  );
  KillBanner? _banner;

  @override
  void initState() {
    super.initState();
    widget.stats.killBanner.addListener(_onKill);
  }

  void _onKill() {
    _banner = widget.stats.killBanner.value;
    if (_banner != null) _c.forward(from: 0);
  }

  @override
  void dispose() {
    widget.stats.killBanner.removeListener(_onKill);
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (_, _) {
        final b = _banner;
        if (b == null || !_c.isAnimating) return const SizedBox.shrink();
        final t = _c.value;
        // Quick pop in, hold, fade out over the last 30%.
        final opacity = t < 0.08
            ? t / 0.08
            : t > 0.7
            ? (1 - (t - 0.7) / 0.3)
            : 1.0;
        final scale = t < 0.08 ? 0.8 + 0.2 * (t / 0.08) : 1.0;
        return Center(
          child: Opacity(
            opacity: opacity.clamp(0.0, 1.0),
            child: Transform.scale(
              scale: scale,
              child: Column(
                children: [
                  Text(
                    'ELIMINATED  ${b.victim.toUpperCase()}',
                    style: const TextStyle(
                      color: Color(0xFFFFC24D),
                      fontSize: 20,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 2,
                      shadows: [
                        Shadow(color: Color(0xCC000000), blurRadius: 6),
                      ],
                    ),
                  ),
                  if (b.streak >= 2)
                    Text(
                      '🔥 ${b.streak} KILL STREAK',
                      style: const TextStyle(
                        color: Color(0xFFFF7043),
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.5,
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _LevelUpBanner extends StatefulWidget {
  const _LevelUpBanner({required this.stats});
  final GameStats stats;

  @override
  State<_LevelUpBanner> createState() => _LevelUpBannerState();
}

class _LevelUpBannerState extends State<_LevelUpBanner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2600),
  );
  int _level = 1;

  @override
  void initState() {
    super.initState();
    widget.stats.levelUp.addListener(_onLevelUp);
  }

  void _onLevelUp() {
    _level = widget.stats.level.value;
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    widget.stats.levelUp.removeListener(_onLevelUp);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (_, _) {
        if (!_controller.isAnimating) return const SizedBox.shrink();
        final t = _controller.value;
        final opacity = t < 0.12
            ? t / 0.12
            : t > 0.78
            ? (1 - t) / 0.22
            : 1.0;
        return Opacity(
          opacity: opacity.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, t < 0.12 ? 8 * (1 - t / 0.12) : 0),
            child: _HudPanel(
              accent: _HudTone.cyan,
              padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.keyboard_double_arrow_up,
                    size: 15,
                    color: _HudTone.cyan,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'CLEARANCE LEVEL $_level',
                    style: const TextStyle(
                      color: _HudTone.text,
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.7,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SystemNoticeBanner extends StatefulWidget {
  const _SystemNoticeBanner({required this.stats});
  final GameStats stats;

  @override
  State<_SystemNoticeBanner> createState() => _SystemNoticeBannerState();
}

class _SystemNoticeBannerState extends State<_SystemNoticeBanner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2200),
  );
  SystemNotice? _notice;

  @override
  void initState() {
    super.initState();
    widget.stats.systemNotice.addListener(_show);
  }

  void _show() {
    _notice = widget.stats.systemNotice.value;
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    widget.stats.systemNotice.removeListener(_show);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _controller,
    builder: (_, _) {
      final notice = _notice;
      if (notice == null || !_controller.isAnimating) {
        return const SizedBox.shrink();
      }
      final t = _controller.value;
      final opacity = t < 0.12
          ? t / 0.12
          : t > 0.78
          ? (1 - t) / 0.22
          : 1.0;
      final color = notice.good ? _HudTone.green : _HudTone.danger;
      return Opacity(
        opacity: opacity.clamp(0.0, 1.0),
        child: Padding(
          padding: const EdgeInsets.only(top: 5),
          child: _HudPanel(
            accent: color,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Text(
              notice.text.toUpperCase(),
              style: TextStyle(
                color: color,
                fontSize: 10,
                fontWeight: FontWeight.w900,
                letterSpacing: 1.2,
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// Red edge vignette: flashes when the local player takes damage and pulses
/// continuously while below 25 hp.
class _DamageVignette extends StatefulWidget {
  const _DamageVignette({required this.stats});
  final GameStats stats;
  @override
  State<_DamageVignette> createState() => _DamageVignetteState();
}

class _DamageVignetteState extends State<_DamageVignette>
    with TickerProviderStateMixin {
  late final AnimationController _flash = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 450),
  );
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);
  int _lastHp = GameConfig.maxHp;

  @override
  void initState() {
    super.initState();
    widget.stats.hp.addListener(_onHp);
  }

  void _onHp() {
    final hp = widget.stats.hp.value;
    if (hp < _lastHp) _flash.forward(from: 0);
    _lastHp = hp;
  }

  @override
  void dispose() {
    widget.stats.hp.removeListener(_onHp);
    _flash.dispose();
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: AnimatedBuilder(
        animation: Listenable.merge([
          _flash,
          _pulse,
          widget.stats.hp,
          widget.stats.maxHp,
        ]),
        builder: (_, _) {
          final flash = _flash.isAnimating ? 1 - _flash.value : 0.0;
          final lowHp =
              widget.stats.hp.value <= widget.stats.maxHp.value * 0.25 &&
              widget.stats.hp.value > 0 &&
              widget.stats.alive.value;
          final pulse = lowHp ? 0.25 + 0.2 * _pulse.value : 0.0;
          final a = (flash * 0.55 + pulse).clamp(0.0, 0.75);
          if (a <= 0.004) return const SizedBox.shrink();
          return IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  radius: 1.1,
                  colors: [
                    const Color(0x00000000),
                    const Color(0x00000000),
                    Color.fromRGBO(200, 24, 36, a),
                  ],
                  stops: const [0, 0.62, 1],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// A red chevron ring segment pointing toward whoever just shot you.
class _DamageDirection extends StatefulWidget {
  const _DamageDirection({required this.stats});
  final GameStats stats;
  @override
  State<_DamageDirection> createState() => _DamageDirectionState();
}

class _DamageDirectionState extends State<_DamageDirection>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 750),
  );
  double _dir = 0;

  @override
  void initState() {
    super.initState();
    widget.stats.damagePing.addListener(_onPing);
  }

  void _onPing() {
    final p = widget.stats.damagePing.value;
    if (p == null) return;
    _dir = p.direction;
    _c.forward(from: 0);
  }

  @override
  void dispose() {
    widget.stats.damagePing.removeListener(_onPing);
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, _) {
          if (!_c.isAnimating) return const SizedBox.shrink();
          return IgnorePointer(
            child: CustomPaint(painter: _DamageArcPainter(_dir, 1 - _c.value)),
          );
        },
      ),
    );
  }
}

class _DamageArcPainter extends CustomPainter {
  _DamageArcPainter(this.direction, this.intensity);
  final double direction; // world angle toward the shooter
  final double intensity; // 1 -> 0

  @override
  void paint(Canvas canvas, Size size) {
    if (intensity <= 0) return;
    final center = size.center(Offset.zero);
    final r = size.shortestSide * 0.22;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round
      ..color = Color.fromRGBO(232, 67, 79, 0.9 * intensity);
    // The game supplies an already-projected screen angle.
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: r),
      direction - 0.45,
      0.9,
      false,
      paint,
    );
  }

  @override
  bool shouldRepaint(_DamageArcPainter old) =>
      old.direction != direction || old.intensity != intensity;
}

class _ScorePanel extends StatelessWidget {
  const _ScorePanel({required this.stats, required this.compact});
  final GameStats stats;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<List<LeaderboardRow>>(
      valueListenable: stats.leaderboard,
      builder: (_, rows, _) {
        final visible = rows.take(compact ? 3 : 8).toList();
        return SizedBox(
          width: compact ? 270 : 390,
          child: _HudPanel(
            accent: _HudTone.cyan,
            padding: EdgeInsets.fromLTRB(
              compact ? 9 : 12,
              8,
              compact ? 9 : 12,
              9,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.leaderboard_outlined,
                      size: 12,
                      color: _HudTone.cyan,
                    ),
                    const SizedBox(width: 6),
                    const Expanded(
                      child: Text('ONLINE KILLBOARD', style: _HudText.eyebrow),
                    ),
                    ValueListenableBuilder<int>(
                      valueListenable: stats.ping,
                      builder: (_, ping, _) => Text(
                        '${rows.length} OPS  •  $ping MS',
                        style: const TextStyle(
                          color: _HudTone.muted,
                          fontSize: 7.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.6,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                _boardHeader(),
                const SizedBox(height: 3),
                if (visible.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      'SYNCING ONLINE OPERATORS…',
                      style: TextStyle(
                        color: _HudTone.muted,
                        fontSize: 8,
                        letterSpacing: 1,
                      ),
                    ),
                  )
                else
                  for (var i = 0; i < visible.length; i++)
                    _boardRow(
                      i + 1,
                      visible[i],
                      visible[i].id == stats.playerId.value,
                    ),
                if (rows.length > visible.length)
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Text(
                      '+${rows.length - visible.length} MORE ONLINE',
                      style: const TextStyle(
                        color: _HudTone.muted,
                        fontSize: 7,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.9,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _boardHeader() => const Row(
    children: [
      SizedBox(width: 22, child: Text('#', style: _HudText.boardHeader)),
      Expanded(child: Text('OPERATOR', style: _HudText.boardHeader)),
      SizedBox(
        width: 30,
        child: Text(
          'LV',
          textAlign: TextAlign.center,
          style: _HudText.boardHeader,
        ),
      ),
      SizedBox(
        width: 28,
        child: Text(
          'K',
          textAlign: TextAlign.center,
          style: _HudText.boardHeader,
        ),
      ),
      SizedBox(
        width: 28,
        child: Text(
          'D',
          textAlign: TextAlign.center,
          style: _HudText.boardHeader,
        ),
      ),
      SizedBox(
        width: 58,
        child: Text(
          'GOLD',
          textAlign: TextAlign.right,
          style: _HudText.boardHeader,
        ),
      ),
    ],
  );

  Widget _boardRow(int rank, LeaderboardRow row, bool self) {
    final color = self ? _HudTone.amber : _HudTone.text;
    return Container(
      height: compact ? 24 : 26,
      margin: const EdgeInsets.only(top: 2),
      padding: const EdgeInsets.symmetric(horizontal: 3),
      decoration: BoxDecoration(
        color: self ? const Color(0x1FFFB84D) : const Color(0x12000000),
        border: Border(
          left: BorderSide(
            color: self ? _HudTone.amber : Colors.transparent,
            width: 2,
          ),
        ),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 19,
            child: Text(
              '$rank',
              style: TextStyle(
                color: rank == 1 ? _HudTone.amber : _HudTone.muted,
                fontSize: 8,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
          Expanded(
            child: Text(
              row.name.toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontSize: compact ? 8 : 9,
                fontWeight: self ? FontWeight.w900 : FontWeight.w700,
                letterSpacing: 0.4,
              ),
            ),
          ),
          _boardNumber(row.level, 30, color),
          _boardNumber(row.kills, 28, _HudTone.amber),
          _boardNumber(row.deaths, 28, _HudTone.danger),
          SizedBox(
            width: 58,
            child: Text(
              '${row.gold}',
              textAlign: TextAlign.right,
              style: TextStyle(
                color: self ? _HudTone.amber : _HudTone.green,
                fontSize: 9,
                fontWeight: FontWeight.w900,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _boardNumber(int value, double width, Color color) => SizedBox(
    width: width,
    child: Text(
      '$value',
      textAlign: TextAlign.center,
      style: TextStyle(
        color: color,
        fontSize: 9,
        fontWeight: FontWeight.w900,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    ),
  );
}

class _HealthPanel extends StatelessWidget {
  const _HealthPanel({required this.stats, required this.compact});
  final GameStats stats;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([stats.hp, stats.maxHp]),
      builder: (_, _) {
        final hp = stats.hp.value;
        final maxHp = stats.maxHp.value;
        final frac = (hp / maxHp).clamp(0.0, 1.0);
        final color = frac > 0.5
            ? _HudTone.green
            : frac > 0.25
            ? _HudTone.amber
            : _HudTone.danger;
        return SizedBox(
          width: compact ? 230 : 286,
          child: _HudPanel(
            accent: color,
            padding: EdgeInsets.fromLTRB(compact ? 11 : 14, 10, 12, 11),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Icon(Icons.monitor_heart_outlined, color: color, size: 14),
                    const SizedBox(width: 7),
                    const Expanded(
                      child: Text(
                        'VITALS // OPERATOR',
                        style: _HudText.eyebrow,
                      ),
                    ),
                    Text(
                      frac <= 0.25 ? 'CRITICAL' : 'NOMINAL',
                      style: TextStyle(
                        color: color,
                        fontSize: 8,
                        letterSpacing: 1.1,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      hp.toString().padLeft(3, '0'),
                      style: TextStyle(
                        color: _HudTone.text,
                        fontSize: compact ? 28 : 34,
                        height: 0.9,
                        fontWeight: FontWeight.w900,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.only(left: 5, bottom: 2),
                      child: Text('HP', style: _HudText.unit),
                    ),
                    Text(
                      '/ $maxHp',
                      style: const TextStyle(
                        color: _HudTone.muted,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _SegmentBar(value: frac, color: color),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                _StaminaStrip(stats: stats),
                const SizedBox(height: 8),
                _ProgressStrip(stats: stats),
                const SizedBox(height: 8),
                _InventoryStrip(stats: stats),
                _AttrPointsHint(stats: stats),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Sprint fuel gauge, directly under the health readout. Turns amber while
/// the tank is below the sprint re-engage floor.
class _StaminaStrip extends StatelessWidget {
  const _StaminaStrip({required this.stats});
  final GameStats stats;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([stats.stamina, stats.maxStamina]),
    builder: (_, _) {
      final max = stats.maxStamina.value;
      final value = stats.stamina.value;
      final frac = max <= 0 ? 0.0 : (value / max).clamp(0.0, 1.0);
      final low = value < GameConfig.sprintMinStamina;
      final color = low ? _HudTone.amber : const Color(0xFF6FD3A8);
      return Row(
        children: [
          Icon(Icons.bolt, size: 11, color: color),
          const SizedBox(width: 3),
          Text(
            'STA',
            style: TextStyle(
              color: color,
              fontSize: 8,
              fontWeight: FontWeight.w900,
              letterSpacing: 1.1,
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(1),
              child: LinearProgressIndicator(
                value: frac,
                minHeight: 3,
                backgroundColor: const Color(0x2AFFFFFF),
                valueColor: AlwaysStoppedAnimation(color),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '${value.round()} / ${max.round()}',
            style: const TextStyle(
              color: _HudTone.muted,
              fontSize: 7,
              fontWeight: FontWeight.w700,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      );
    },
  );
}

/// One-line call to action while attribute points sit unspent.
class _AttrPointsHint extends StatelessWidget {
  const _AttrPointsHint({required this.stats});
  final GameStats stats;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: stats.attrPoints,
    builder: (_, points, _) {
      if (points <= 0) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Row(
          children: [
            const Icon(Icons.trending_up, size: 12, color: _HudTone.cyan),
            const SizedBox(width: 4),
            Text(
              'C  ATTRIBUTE POINTS ×$points',
              style: const TextStyle(
                color: _HudTone.cyan,
                fontSize: 8,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.7,
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _InventoryStrip extends StatelessWidget {
  const _InventoryStrip({required this.stats});
  final GameStats stats;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([
      stats.gold,
      stats.potions,
      stats.potionCooldown,
    ]),
    builder: (_, _) {
      final cooldown = stats.potionCooldown.value;
      return Row(
        children: [
          const Icon(
            Icons.monetization_on_outlined,
            size: 12,
            color: _HudTone.amber,
          ),
          const SizedBox(width: 4),
          Text(
            '${stats.gold.value} GOLD',
            style: const TextStyle(
              color: _HudTone.amber,
              fontSize: 8,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.7,
            ),
          ),
          const Spacer(),
          Icon(
            Icons.local_drink_outlined,
            size: 12,
            color: cooldown > 0 ? _HudTone.muted : _HudTone.green,
          ),
          const SizedBox(width: 4),
          Text(
            cooldown > 0
                ? 'POTION ${cooldown.ceil()}s'
                : 'Q  POTION ×${stats.potions.value}',
            style: TextStyle(
              color: cooldown > 0 ? _HudTone.muted : _HudTone.green,
              fontSize: 8,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.7,
            ),
          ),
        ],
      );
    },
  );
}

class _ProgressStrip extends StatelessWidget {
  const _ProgressStrip({required this.stats});
  final GameStats stats;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([stats.level, stats.xp, stats.xpNext]),
      builder: (_, _) {
        final level = stats.level.value;
        final xp = stats.xp.value;
        final base = Progression.xpForLevel(level);
        final next = stats.xpNext.value;
        final span = next - base;
        final progress = span <= 0 ? 1.0 : ((xp - base) / span).clamp(0.0, 1.0);
        return Row(
          children: [
            Text(
              'LV ${level.toString().padLeft(2, '0')}',
              style: const TextStyle(
                color: _HudTone.cyan,
                fontSize: 9,
                fontWeight: FontWeight.w900,
                letterSpacing: 1.1,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(1),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 3,
                  backgroundColor: const Color(0x2AFFFFFF),
                  valueColor: const AlwaysStoppedAnimation(_HudTone.cyan),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              level >= Progression.maxLevel ? 'MAX' : '$xp / $next XP',
              style: const TextStyle(
                color: _HudTone.muted,
                fontSize: 7,
                fontWeight: FontWeight.w700,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _AmmoPanel extends StatelessWidget {
  const _AmmoPanel({required this.stats, required this.compact});
  final GameStats stats;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: compact ? 174 : 218,
      child: _HudPanel(
        accent: _HudTone.amber,
        padding: EdgeInsets.fromLTRB(compact ? 11 : 14, 9, 12, 10),
        child: ValueListenableBuilder<bool>(
          valueListenable: stats.reloading,
          builder: (_, reloading, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Row(
                children: [
                  Icon(Icons.gps_fixed, color: _HudTone.amber, size: 13),
                  SizedBox(width: 7),
                  Expanded(
                    child: Text('PRIMARY // AR', style: _HudText.eyebrow),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              if (reloading)
                _ReloadState(compact: compact)
              else
                ValueListenableBuilder<int>(
                  valueListenable: stats.ammo,
                  builder: (_, ammo, _) {
                    final low = ammo <= 5;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        RichText(
                          text: TextSpan(
                            children: [
                              TextSpan(
                                text: ammo.toString().padLeft(2, '0'),
                                style: TextStyle(
                                  color: low ? _HudTone.danger : _HudTone.text,
                                  fontSize: compact ? 32 : 39,
                                  height: 0.95,
                                  fontWeight: FontWeight.w900,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                              TextSpan(
                                text: ' / ${GameConfig.magazine}',
                                style: const TextStyle(
                                  color: _HudTone.muted,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 6),
                        _RoundBar(ammo: ammo, low: low),
                      ],
                    );
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SegmentBar extends StatelessWidget {
  const _SegmentBar({required this.value, required this.color});
  final double value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final lit = (value * 10).ceil();
    return Row(
      children: [
        for (var i = 0; i < 10; i++)
          Expanded(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              height: 9,
              margin: EdgeInsets.only(right: i == 9 ? 0 : 2),
              decoration: BoxDecoration(
                color: i < lit ? color : const Color(0x2AFFFFFF),
                borderRadius: BorderRadius.circular(1),
                boxShadow: i < lit
                    ? [
                        BoxShadow(
                          color: color.withValues(alpha: 0.22),
                          blurRadius: 4,
                        ),
                      ]
                    : null,
              ),
            ),
          ),
      ],
    );
  }
}

class _ReloadState extends StatelessWidget {
  const _ReloadState({required this.compact});
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(
          'MAG SWAP',
          style: TextStyle(
            color: _HudTone.amber,
            fontSize: compact ? 18 : 21,
            fontWeight: FontWeight.w900,
            letterSpacing: 1.6,
          ),
        ),
        const SizedBox(height: 8),
        TweenAnimationBuilder<double>(
          key: const ValueKey('reload-progress'),
          tween: Tween(begin: 0, end: 1),
          duration: Duration(
            milliseconds: (GameConfig.reloadTime * 1000).round(),
          ),
          builder: (_, value, _) => SizedBox(
            height: 4,
            child: LinearProgressIndicator(
              value: value,
              backgroundColor: const Color(0x2AFFFFFF),
              valueColor: const AlwaysStoppedAnimation(_HudTone.amber),
            ),
          ),
        ),
      ],
    );
  }
}

class _RoundBar extends StatelessWidget {
  const _RoundBar({required this.ammo, required this.low});
  final int ammo;
  final bool low;

  @override
  Widget build(BuildContext context) {
    final filled = (ammo / GameConfig.magazine * 6).ceil();
    final color = low ? _HudTone.danger : _HudTone.amber;
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        for (var i = 0; i < 6; i++)
          Container(
            width: 13,
            height: 3,
            margin: EdgeInsets.only(left: i == 0 ? 0 : 4),
            color: i < filled ? color : const Color(0x2AFFFFFF),
          ),
      ],
    );
  }
}

class _KillFeed extends StatelessWidget {
  const _KillFeed({required this.stats, required this.compact});
  final GameStats stats;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<List<KillFeedEntry>>(
      valueListenable: stats.killFeed,
      builder: (_, feed, _) {
        if (feed.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (!compact)
              const Padding(
                padding: EdgeInsets.only(right: 2, bottom: 5),
                child: Text('ENGAGEMENT LOG', style: _HudText.eyebrow),
              ),
            for (final e in feed.reversed)
              Container(
                margin: const EdgeInsets.only(bottom: 6),
                constraints: BoxConstraints(maxWidth: compact ? 230 : 300),
                padding: const EdgeInsets.fromLTRB(9, 6, 10, 6),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: e.self
                        ? const [Color(0xE643171B), Color(0xD414171B)]
                        : const [Color(0xD5161A1D), Color(0xB80C0F11)],
                  ),
                  border: Border(
                    left: BorderSide(
                      color: e.self ? _HudTone.danger : _HudTone.amber,
                      width: 2,
                    ),
                    top: const BorderSide(color: _HudTone.line),
                    right: const BorderSide(color: _HudTone.line),
                    bottom: const BorderSide(color: _HudTone.line),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        e.killer.toUpperCase(),
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: _HudTone.cyan,
                          fontWeight: FontWeight.w800,
                          fontSize: 10,
                          letterSpacing: 0.4,
                        ),
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 7),
                      child: Icon(
                        Icons.my_location,
                        size: 11,
                        color: _HudTone.amber,
                      ),
                    ),
                    Flexible(
                      child: Text(
                        e.victim.toUpperCase(),
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFFF4A5A5),
                          fontWeight: FontWeight.w800,
                          fontSize: 10,
                          letterSpacing: 0.4,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

class _RespawnOverlay extends StatelessWidget {
  const _RespawnOverlay({required this.stats});
  final GameStats stats;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: stats.alive,
      builder: (_, alive, _) {
        if (alive) return const SizedBox.shrink();
        return Positioned.fill(
          child: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: RadialGradient(
                colors: [Color(0x551A080A), Color(0xD907090A)],
                stops: [0, 1],
              ),
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 410),
                child: _HudPanel(
                  accent: _HudTone.danger,
                  padding: const EdgeInsets.fromLTRB(28, 22, 28, 24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.warning_amber_rounded,
                        color: _HudTone.danger,
                        size: 28,
                      ),
                      const SizedBox(height: 10),
                      const Text(
                        'OPERATOR DOWN',
                        style: TextStyle(
                          color: _HudTone.danger,
                          fontSize: 27,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 3.4,
                        ),
                      ),
                      const SizedBox(height: 7),
                      const Text(
                        'SIGNAL LOST // RECOVERY PROTOCOL ACTIVE',
                        style: _HudText.eyebrow,
                      ),
                      const SizedBox(height: 20),
                      Container(height: 1, color: _HudTone.line),
                      const SizedBox(height: 15),
                      ValueListenableBuilder<double>(
                        valueListenable: stats.respawnIn,
                        builder: (_, t, _) => Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            const Padding(
                              padding: EdgeInsets.only(bottom: 4),
                              child: Text('REDEPLOY IN', style: _HudText.unit),
                            ),
                            const SizedBox(width: 10),
                            Text(
                              t.ceil().toString().padLeft(2, '0'),
                              style: const TextStyle(
                                color: _HudTone.text,
                                fontSize: 34,
                                height: 0.9,
                                fontWeight: FontWeight.w900,
                                fontFeatures: [FontFeature.tabularFigures()],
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
      },
    );
  }
}

class _StatsPanel extends StatelessWidget {
  const _StatsPanel({required this.stats});
  final GameStats stats;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: stats.statsPanelOpen,
    builder: (_, open, _) {
      if (!open) return const SizedBox.shrink();
      return Positioned.fill(
        child: Container(
          color: const Color(0xC90A0C12),
          alignment: Alignment.center,
          child: AnimatedBuilder(
            animation: Listenable.merge([
              stats.attrs,
              stats.attrPoints,
              stats.hp,
              stats.maxHp,
              stats.stamina,
              stats.maxStamina,
              stats.level,
            ]),
            builder: (_, _) {
              final attrs = stats.attrs.value;
              return ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 470),
                child: _HudPanel(
                  accent: _HudTone.cyan,
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          const Icon(
                            Icons.account_tree_outlined,
                            color: _HudTone.cyan,
                            size: 20,
                          ),
                          const SizedBox(width: 10),
                          const Expanded(
                            child: Text(
                              'OPERATOR ATTRIBUTES',
                              style: TextStyle(
                                color: _HudTone.text,
                                fontSize: 15,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 1.8,
                              ),
                            ),
                          ),
                          Text(
                            '${stats.attrPoints.value} POINTS AVAILABLE',
                            style: TextStyle(
                              color: stats.attrPoints.value > 0
                                  ? _HudTone.amber
                                  : _HudTone.muted,
                              fontSize: 9,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'LEVEL ${stats.level.value}  •  '
                        '${stats.hp.value}/${stats.maxHp.value} HP  •  '
                        '${stats.stamina.value.round()}/${stats.maxStamina.value.round()} STAMINA',
                        style: const TextStyle(
                          color: _HudTone.muted,
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 16),
                      _AttributeRow(
                        keyLabel: '1',
                        title: 'DAMAGE',
                        value: attrs.dmg,
                        detail: 'Increases rifle damage',
                        onSpend: () => stats.spendAttribute('dmg'),
                        enabled: stats.attrPoints.value > 0,
                      ),
                      _AttributeRow(
                        keyLabel: '2',
                        title: 'VITALITY',
                        value: attrs.vit,
                        detail: 'Expands maximum health',
                        onSpend: () => stats.spendAttribute('vit'),
                        enabled: stats.attrPoints.value > 0,
                      ),
                      _AttributeRow(
                        keyLabel: '3',
                        title: 'ENDURANCE',
                        value: attrs.end,
                        detail: 'Expands the sprint stamina pool',
                        onSpend: () => stats.spendAttribute('end'),
                        enabled: stats.attrPoints.value > 0,
                      ),
                      _AttributeRow(
                        keyLabel: '4',
                        title: 'AGILITY',
                        value: attrs.agi,
                        detail: 'Increases movement speed',
                        onSpend: () => stats.spendAttribute('agi'),
                        enabled: stats.attrPoints.value > 0,
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'PRESS C OR ESC TO CLOSE',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: _HudTone.muted,
                          fontSize: 8,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.2,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      );
    },
  );
}

class _AttributeRow extends StatelessWidget {
  const _AttributeRow({
    required this.keyLabel,
    required this.title,
    required this.value,
    required this.detail,
    required this.onSpend,
    required this.enabled,
  });

  final String keyLabel;
  final String title;
  final int value;
  final String detail;
  final VoidCallback onSpend;
  final bool enabled;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: enabled ? onSpend : null,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          decoration: BoxDecoration(
            color: const Color(0x1FFFFFFF),
            border: Border.all(color: _HudTone.line),
          ),
          child: Row(
            children: [
              _KeyCap(keyLabel),
              const SizedBox(width: 7),
              SizedBox(width: 92, child: Text(title, style: _HudText.eyebrow)),
              Text(
                value.toString().padLeft(2, '0'),
                style: const TextStyle(
                  color: _HudTone.cyan,
                  fontSize: 17,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  detail,
                  style: const TextStyle(color: _HudTone.muted, fontSize: 9),
                ),
              ),
              Icon(
                Icons.add_circle_outline,
                size: 17,
                color: enabled ? _HudTone.amber : _HudTone.muted,
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _ConnectionOverlay extends StatelessWidget {
  const _ConnectionOverlay({required this.stats});
  final GameStats stats;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String>(
      valueListenable: stats.connection,
      builder: (_, conn, _) {
        if (conn == 'connected') return const SizedBox.shrink();
        final connecting = conn == 'connecting' || conn == 'reconnecting';
        return Positioned.fill(
          child: Container(
            color: const Color(0xCC0A0C12),
            alignment: Alignment.center,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (connecting) ...[
                  const SizedBox(
                    width: 34,
                    height: 34,
                    child: CircularProgressIndicator(strokeWidth: 3),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    conn == 'reconnecting'
                        ? 'Connection lost — reconnecting…'
                        : 'Connecting to arena…',
                    style: const TextStyle(color: Colors.white, fontSize: 18),
                  ),
                ] else ...[
                  const Icon(
                    Icons.wifi_off,
                    color: Color(0xFFF0685C),
                    size: 40,
                  ),
                  const SizedBox(height: 14),
                  Text(
                    conn == 'error' ? 'Could not connect' : 'Disconnected',
                    style: const TextStyle(
                      color: Color(0xFFF0685C),
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ValueListenableBuilder<String?>(
                    valueListenable: stats.connectionError,
                    builder: (_, err, _) => Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 40),
                      child: Text(
                        err ??
                            'Is the game server running?\n'
                                'Start it with:  dart run bin/server.dart',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Color(0x99FFFFFF),
                          fontSize: 13,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _LeaveButton extends StatelessWidget {
  const _LeaveButton({required this.onLeave, required this.compact});
  final VoidCallback onLeave;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(2),
        onTap: onLeave,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 9 : 11,
            vertical: 8,
          ),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xE11A1E21), Color(0xC50D1012)],
            ),
            borderRadius: BorderRadius.circular(2),
            border: Border.all(color: _HudTone.lineStrong),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.logout, size: 14, color: _HudTone.muted),
              if (!compact) ...[
                const SizedBox(width: 6),
                const Text(
                  'EXFIL',
                  style: TextStyle(
                    color: _HudTone.muted,
                    fontSize: 9,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.4,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ControlsHint extends StatelessWidget {
  const _ControlsHint();
  @override
  Widget build(BuildContext context) {
    return _HudPanel(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _KeyCap('WASD'),
          _ActionLabel('MOVE'),
          _Dot(),
          _KeyCap('MOUSE'),
          _ActionLabel('AIM / FIRE'),
          _Dot(),
          _KeyCap('SHIFT'),
          _ActionLabel('SPRINT'),
          _Dot(),
          _KeyCap('R'),
          _ActionLabel('RELOAD'),
          _Dot(),
          _KeyCap('Q'),
          _ActionLabel('POTION'),
          _Dot(),
          _KeyCap('E'),
          _ActionLabel('BUY POTION'),
          _Dot(),
          _KeyCap('C'),
          _ActionLabel('ATTRIBUTES'),
        ],
      ),
    );
  }
}

class _KeyCap extends StatelessWidget {
  const _KeyCap(this.label);
  final String label;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(right: 5),
    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
    decoration: BoxDecoration(
      color: const Color(0x22FFFFFF),
      border: Border.all(color: _HudTone.lineStrong),
      borderRadius: BorderRadius.circular(2),
    ),
    child: Text(
      label,
      style: const TextStyle(
        color: _HudTone.text,
        fontSize: 8,
        fontWeight: FontWeight.w900,
        letterSpacing: 0.6,
      ),
    ),
  );
}

class _ActionLabel extends StatelessWidget {
  const _ActionLabel(this.label);
  final String label;

  @override
  Widget build(BuildContext context) => Text(
    label,
    style: const TextStyle(
      color: _HudTone.muted,
      fontSize: 8,
      fontWeight: FontWeight.w700,
      letterSpacing: 0.8,
    ),
  );
}

class _Dot extends StatelessWidget {
  const _Dot();
  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.symmetric(horizontal: 8),
    child: Text('/', style: TextStyle(color: _HudTone.lineStrong)),
  );
}

class _HudTone {
  const _HudTone._();

  static const text = Color(0xFFF1F4ED);
  static const muted = Color(0xFFA2AAA5);
  static const amber = Color(0xFFFFB84D);
  static const cyan = Color(0xFF73D7E8);
  static const green = Color(0xFF77D79B);
  static const danger = Color(0xFFFF5964);
  static const line = Color(0x2EFFFFFF);
  static const lineStrong = Color(0x52FFFFFF);
}

class _HudText {
  const _HudText._();

  static const eyebrow = TextStyle(
    color: _HudTone.muted,
    fontSize: 8,
    height: 1,
    fontWeight: FontWeight.w800,
    letterSpacing: 1.5,
  );
  static const boardHeader = TextStyle(
    color: _HudTone.muted,
    fontSize: 7,
    fontWeight: FontWeight.w900,
    letterSpacing: 0.7,
  );
  static const unit = TextStyle(
    color: _HudTone.muted,
    fontSize: 9,
    fontWeight: FontWeight.w900,
    letterSpacing: 1.2,
  );
}

/// Dark battlefield instrumentation panel with subtle corner registration
/// marks. It is deliberately opaque enough to remain readable over terrain.
class _HudPanel extends StatelessWidget {
  const _HudPanel({
    required this.child,
    this.padding,
    this.accent = _HudTone.amber,
  });
  final Widget child;
  final EdgeInsets? padding;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      foregroundPainter: _PanelMarksPainter(accent),
      child: Container(
        padding:
            padding ?? const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xE8171B1E), Color(0xD70A0D0F)],
          ),
          borderRadius: BorderRadius.circular(3),
          border: Border.all(color: _HudTone.line),
          boxShadow: const [
            BoxShadow(
              color: Color(0x70000000),
              blurRadius: 14,
              offset: Offset(0, 5),
            ),
          ],
        ),
        child: child,
      ),
    );
  }
}

class _PanelMarksPainter extends CustomPainter {
  const _PanelMarksPainter(this.accent);
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = accent.withValues(alpha: 0.9)
      ..strokeWidth = 1.4
      ..style = PaintingStyle.stroke;
    const n = 7.0;
    canvas.drawLine(const Offset(0, n), Offset.zero, p);
    canvas.drawLine(Offset.zero, const Offset(n, 0), p);
    canvas.drawLine(
      Offset(size.width - n, size.height),
      Offset(size.width, size.height),
      p,
    );
    canvas.drawLine(
      Offset(size.width, size.height),
      Offset(size.width, size.height - n),
      p,
    );
  }

  @override
  bool shouldRepaint(_PanelMarksPainter old) => old.accent != accent;
}
