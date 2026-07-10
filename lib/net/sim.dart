/// Shared movement + ballistics simulation.
///
/// Both the Flutter client and the authoritative server import THIS file for
/// collision and ray math, so the two sides can never disagree about where a
/// wall stops a player or a bullet. Like [protocol], it must stay pure Dart
/// (`dart:math` only) so it compiles for the server VM and every client
/// target.
library;

import 'dart:math' as math;

import 'protocol.dart';
import 'zones.dart';

// ---- Movement/fire validation rules (enforced by the server, mirrored by
// ---- the client's reconciliation) ------------------------------------------

/// Travel allowance refill rate: flat-out running speed plus a little slack
/// for network jitter and coordinate quantization.
const double moveBudgetRate =
    GameConfig.moveSpeed * GameConfig.runMultiplier * 1.12;

/// Burst cap on the travel allowance (~a quarter second of running) so
/// batched inputs after a hiccup still fit, but nobody outruns the cap.
const double moveBudgetCap = moveBudgetRate * 0.25;

/// A single input asking to travel farther than this is stale (sent before a
/// respawn teleport landed) or spoofed; the server ignores it outright.
const double moveRejectDistance = moveBudgetCap * 2;

/// How far a claimed muzzle origin may sit from the server's idea of the
/// shooter (muzzle length + one input interval of movement, with margin).
const double maxMuzzleOffset = 80;

/// When the server's position for the local player differs from the client's
/// prediction by more than this, the client adopts the server position.
/// Below it, gaps are treated as normal in-flight latency.
const double reconcileDistance = 120;

/// True if a player-sized circle at (x, y) overlaps any wall. Pass [map] to
/// test against a specific zone; the default is the classic arena layout.
bool circleBlocked(
  double x,
  double y, {
  double radius = GameConfig.playerRadius,
  ZoneMap? map,
}) {
  for (final o in map?.obstacles ?? GameConfig.obstacles) {
    // Circle vs AABB: closest point on the box to the circle centre.
    final cx = _clamp(x, o[0], o[0] + o[2]);
    final cy = _clamp(y, o[1], o[1] + o[3]);
    final dx = x - cx, dy = y - cy;
    if (dx * dx + dy * dy < radius * radius) return true;
  }
  return false;
}

/// Move a player circle from (fromX, fromY) toward (toX, toY), sliding along
/// walls instead of sticking, and clamping to the world bounds.
///
/// The step is swept in sub-steps no longer than [radius] so a large
/// displacement (lag spike, speed hack) can't tunnel through a thin wall.
/// Each sub-step is axis-separated: X is tried first, then Y, which is what
/// produces the wall slide.
({double x, double y}) movePlayer(
  double fromX,
  double fromY,
  double toX,
  double toY, {
  double radius = GameConfig.playerRadius,
  ZoneMap? map,
}) {
  var x = fromX, y = fromY;
  final dx = toX - fromX, dy = toY - fromY;
  final dist = math.sqrt(dx * dx + dy * dy);
  final steps = dist <= radius ? 1 : (dist / radius).ceil();
  final sx = dx / steps, sy = dy / steps;
  for (var i = 0; i < steps; i++) {
    x = _slideAxis(x, sx, (v) => circleBlocked(v, y, radius: radius, map: map));
    y = _slideAxis(y, sy, (v) => circleBlocked(x, v, radius: radius, map: map));
  }
  return (
    x: _clamp(x, radius, (map?.w ?? GameConfig.worldW) - radius),
    y: _clamp(y, radius, (map?.h ?? GameConfig.worldH) - radius),
  );
}

/// Advance one axis by [step], or — when that lands in a wall — bisect to
/// the contact point so players rest flush against cover (sub-0.1px) no
/// matter the caller's step size. That keeps the 60fps client prediction and
/// the per-input server validation pinned to the same wall-hug distance.
double _slideAxis(double v, double step, bool Function(double) blocked) {
  final n = v + step;
  if (!blocked(n)) return n;
  var lo = v, hi = n;
  for (var i = 0; i < 8; i++) {
    final mid = (lo + hi) / 2;
    if (blocked(mid)) {
      hi = mid;
    } else {
      lo = mid;
    }
  }
  return lo;
}

/// Distance along a ray from (ox, oy) at [angle] to the nearest wall, capped
/// at [maxDist]. This is the single line-of-sight rule for bullets: the
/// server uses it to resolve hits, the client to clip tracers.
double wallDistance(
  double ox,
  double oy,
  double angle, {
  double maxDist = GameConfig.bulletRange,
  ZoneMap? map,
}) {
  final dx = math.cos(angle), dy = math.sin(angle);
  var best = maxDist;
  for (final o in map?.obstacles ?? GameConfig.obstacles) {
    final t = rayAabb(ox, oy, dx, dy, o[0], o[1], o[2], o[3]);
    if (t != null && t < best) best = t;
  }
  return best;
}

/// Ray vs axis-aligned box. Returns the distance along (dx, dy) to the first
/// intersection, or null if the ray misses. (dx, dy) must be unit length.
double? rayAabb(
  double ox,
  double oy,
  double dx,
  double dy,
  double bx,
  double by,
  double bw,
  double bh,
) {
  final minX = bx, minY = by, maxX = bx + bw, maxY = by + bh;
  var tmin = -double.infinity, tmax = double.infinity;

  if (dx.abs() < 1e-9) {
    if (ox < minX || ox > maxX) return null;
  } else {
    var t1 = (minX - ox) / dx;
    var t2 = (maxX - ox) / dx;
    if (t1 > t2) {
      final tmp = t1;
      t1 = t2;
      t2 = tmp;
    }
    tmin = math.max(tmin, t1);
    tmax = math.min(tmax, t2);
  }
  if (dy.abs() < 1e-9) {
    if (oy < minY || oy > maxY) return null;
  } else {
    var t1 = (minY - oy) / dy;
    var t2 = (maxY - oy) / dy;
    if (t1 > t2) {
      final tmp = t1;
      t1 = t2;
      t2 = tmp;
    }
    tmin = math.max(tmin, t1);
    tmax = math.min(tmax, t2);
  }
  if (tmax < tmin || tmax < 0) return null;
  return tmin >= 0 ? tmin : tmax;
}

/// Ray vs a mob's standing billboard: distance along the unit direction
/// (dx, dy) from (ox, oy) into the sprite the player actually sees —
/// [MobType.radius] to each side of the feet, [MobType.height] up to the
/// crown, and a small ground footprint below — or null on a miss. Mobs are
/// hit-tested against this box (not the flat feet circle) so shots that
/// visually cross the body land from any approach angle; the crosshair's
/// height on the same box zones the damage ([MobType.hitZoneFor]). Shared
/// so server hit resolution and client tracer clipping agree on where a
/// bullet stops in a mob. Like [rayCircle], a muzzle already inside the
/// body counts as a miss.
double? rayMobBillboard(
  double ox,
  double oy,
  double dx,
  double dy,
  double mobX,
  double mobY,
  MobType type,
) {
  final r = type.radius;
  final left = mobX - r, top = mobY - type.height;
  final w = r * 2, h = type.height + r * 0.8;
  if (ox >= left && ox <= left + w && oy >= top && oy <= top + h) return null;
  return rayAabb(ox, oy, dx, dy, left, top, w, h);
}

/// Ray vs circle: distance along the unit direction (dx, dy) from (ox, oy)
/// to the first intersection with the circle at (cx, cy), or null on a miss.
double? rayCircle(
  double ox,
  double oy,
  double dx,
  double dy,
  double cx,
  double cy,
  double r,
) {
  final fx = cx - ox, fy = cy - oy;
  final tca = fx * dx + fy * dy;
  if (tca < 0) return null;
  final d2 = fx * fx + fy * fy - tca * tca;
  if (d2 > r * r) return null;
  final t = tca - math.sqrt(r * r - d2);
  return t > 0 ? t : null;
}

double _clamp(double v, double lo, double hi) =>
    v < lo ? lo : (v > hi ? hi : v);
