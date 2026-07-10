#!/usr/bin/env python3
"""Generate the war-torn battlefield terrain tile sheet for gun_arena.

Produces assets/images/map/terrain.png: a 4x4 sheet of 256px top-down ground
tiles (row-major, indices 0-15) with 4px wrap-extruded padding per tile
(pitch 264) so bilinear filtering never bleeds across atlas cells.

Seamlessness is guaranteed by construction:
  * every non-ash tile shares the exact same periodic "scorched base";
  * all road tiles share one periodic asphalt texture and one edge-erosion
    field that is windowed to zero at tile borders, so any road tile joins
    any other with a clean, matching cross-section;
  * per-tile overlays (craters, rubble, vehicles, fire...) fade out inside a
    margin so they never touch a tile edge;
  * run-direction features (roads, sandbags, wire) repeat with a pitch that
    divides 256 and are drawn with wraparound.

Usage: tool/gen_terrain.py [--no-quantize]
"""

import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

S = 256          # tile content size
PAD = 4          # extruded padding per tile side
PITCH = S + 2 * PAD
MARGIN = 14      # overlays vanish inside this distance from tile edges

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "assets" / "images" / "map" / "terrain.png"
PREVIEW = ROOT / "outputs" / "terrain_preview.png"


# ---------------------------------------------------------------- noise ----

def fbm(seed, beta=1.8, size=S):
    """Periodic fractal noise in [0,1] via spectral synthesis."""
    rng = np.random.default_rng(seed)
    white = rng.normal(size=(size, size))
    spec = np.fft.fft2(white)
    fy = np.fft.fftfreq(size)[:, None]
    fx = np.fft.fftfreq(size)[None, :]
    f = np.sqrt(fx * fx + fy * fy)
    f[0, 0] = 1.0
    filt = 1.0 / f ** beta
    filt[0, 0] = 0.0
    img = np.real(np.fft.ifft2(spec * filt))
    img -= img.min()
    img /= img.max()
    return img.astype(np.float32)


def fbm1(seed, n=S, beta=1.5):
    """Periodic 1-D fractal noise in [0,1]."""
    rng = np.random.default_rng(seed)
    spec = np.fft.fft(rng.normal(size=n))
    f = np.abs(np.fft.fftfreq(n))
    f[0] = 1.0
    filt = 1.0 / f ** beta
    filt[0] = 0.0
    sig = np.real(np.fft.ifft(spec * filt))
    sig -= sig.min()
    sig /= sig.max()
    return sig.astype(np.float32)


def smoothstep(t):
    t = np.clip(t, 0.0, 1.0)
    return t * t * (3 - 2 * t)


YY, XX = np.mgrid[0:S, 0:S].astype(np.float32)


def edge_window(margin=MARGIN):
    """1 in the tile interior, smoothly 0 at every edge."""
    x = np.arange(S, dtype=np.float32)
    wx = np.clip(np.minimum(x, S - 1 - x) / margin, 0, 1)
    return smoothstep(np.minimum(wx[None, :], wx[:, None]))


WINDOW = edge_window()


def crack_mask(seed, npts=42, width=1.6, warp=7.0):
    """Periodic voronoi-edge crack network, 1 on cracks."""
    rng = np.random.default_rng(seed)
    pts = rng.uniform(0, S, size=(npts, 2))
    wx = (fbm(seed + 101, 2.0) - 0.5) * 2 * warp
    wy = (fbm(seed + 102, 2.0) - 0.5) * 2 * warp
    px = (XX + wx) % S
    py = (YY + wy) % S
    d1 = np.full((S, S), 1e9, np.float32)
    d2 = d1.copy()
    for cx, cy in pts:
        dx = np.abs(px - cx)
        dx = np.minimum(dx, S - dx)
        dy = np.abs(py - cy)
        dy = np.minimum(dy, S - dy)
        d = np.sqrt(dx * dx + dy * dy)
        closer = d < d1
        d2 = np.where(closer, d1, np.minimum(d2, d))
        d1 = np.where(closer, d, d1)
    return np.clip(1.0 - (d2 - d1) / width, 0, 1)


# ------------------------------------------------------------ composing ----

def C(*rgb):
    return np.array(rgb, np.float32)


def blend(base, color, alpha):
    """base (H,W,3) toward color by alpha (H,W)."""
    a = np.clip(alpha, 0, 1)[..., None]
    return base * (1 - a) + np.asarray(color, np.float32) * a


def paste_rgba(base, overlay_img, windowed=True):
    """Composite a PIL RGBA overlay onto a float RGB array."""
    ov = np.asarray(overlay_img, np.float32)
    a = ov[..., 3] / 255.0
    if windowed:
        a = a * WINDOW
    return base * (1 - a[..., None]) + ov[..., :3] * a[..., None]


# ---------------------------------------------------------------- bases ----

def make_scorched_base():
    broad = fbm(10, 2.3)
    mid = fbm(11, 1.3)
    grit = fbm(12, 0.7)
    t = 0.52 * broad + 0.30 * mid + 0.18 * grit
    img = C(56, 49, 41) + (C(103, 91, 75) - C(56, 49, 41)) * t[..., None]

    # charcoal scorch blotches — several small ones per tile at low contrast,
    # so the per-tile repeat of the shared base doesn't read as a dot grid
    b = 0.75 * fbm(13, 1.9) + 0.25 * fbm(17, 1.1)
    scorch = smoothstep((0.30 - b) / 0.12)
    img = blend(img, C(35, 32, 29), 0.42 * scorch)

    # dried-mud crack plates
    cm = crack_mask(14, npts=72, width=1.4)
    img = blend(img, C(29, 25, 21), 0.6 * cm)
    # faint secondary hairline cracks
    cm2 = crack_mask(15, npts=110, width=1.0, warp=5.0)
    img = blend(img, C(38, 33, 28), 0.35 * cm2)

    # soot / grit speckle
    spk = fbm(16, 0.4)
    img = blend(img, C(24, 22, 20), 0.25 * (spk > 0.72))
    img = blend(img, C(118, 106, 88), 0.2 * (spk < 0.26))
    return img


def make_ash_base():
    broad = fbm(20, 2.4)
    mid = fbm(21, 1.1)
    warp = fbm(22, 2.6)
    ripple = 0.5 + 0.5 * np.sin(2 * np.pi * (5 * YY / S + 1.5 * warp))
    t = 0.22 * ripple + 0.50 * broad + 0.28 * mid
    img = C(139, 135, 126) + (C(191, 187, 177) - C(139, 135, 126)) * t[..., None]
    spk = fbm(23, 0.4)
    img = blend(img, C(110, 106, 99), 0.3 * (spk > 0.74))
    img = blend(img, C(208, 205, 196), 0.25 * (spk < 0.24))
    return img


def make_asphalt():
    broad = fbm(40, 2.1)
    grit = fbm(41, 0.6)
    t = 0.6 * broad + 0.4 * grit
    img = C(52, 52, 54) + (C(78, 78, 80) - C(52, 52, 54)) * t[..., None]
    # pale aggregate flecks
    img = blend(img, C(104, 103, 100), 0.3 * (grit > 0.78))
    cm = crack_mask(42, npts=64, width=1.2, warp=5.0)
    img = blend(img, C(30, 30, 32), 0.55 * cm)
    return img


SCORCHED = make_scorched_base()
ASH = make_ash_base()
ASPHALT = make_asphalt()

ROAD_HALF = 80.0     # road half-width in px
ROAD_ERO = (fbm(43, 1.2) - 0.5) * WINDOW   # edge erosion, zero at tile borders


# ------------------------------------------------------------ road tiles ---

def road_alpha(dist):
    """Coverage mask from a distance-to-centerline field, ragged mid-tile
    but exactly straight at the tile borders (shared erosion field)."""
    return np.clip((ROAD_HALF + ROAD_ERO * 22 - dist) / 6.0, 0, 1)


def lane_marks(base, vertical=True, seed=45):
    """Worn dashed center line; dashes keep clear of tile edges."""
    along = YY if vertical else XX
    across = XX if vertical else YY
    dash = ((along % 32) >= 8) & ((along % 32) < 26)
    line = np.abs(across - S / 2) < 2.2
    worn = smoothstep((fbm(seed, 1.5) - 0.35) / 0.3)
    return blend(base, C(176, 170, 150), 0.55 * (dash & line) * worn)


def road_damage(img, alpha, seed=46):
    """Potholes: base earth showing through the asphalt, windowed."""
    ph = 0.7 * fbm(seed, 2.6) + 0.3 * fbm(seed + 500, 1.1)
    holes = smoothstep((0.27 - ph) / 0.06) * WINDOW * alpha
    img = blend(img, C(47, 41, 35), 0.9 * holes)
    return blend(img, C(24, 21, 18), 0.5 * smoothstep((0.23 - ph) / 0.04) * WINDOW * alpha)


def tile_road_v():
    a = road_alpha(np.abs(XX - S / 2))
    img = SCORCHED * (1 - a[..., None]) + ASPHALT * a[..., None]
    img = lane_marks(img, vertical=True)
    return road_damage(img, a)


def tile_road_h():
    a = road_alpha(np.abs(YY - S / 2))
    img = SCORCHED * (1 - a[..., None]) + ASPHALT * a[..., None]
    img = lane_marks(img, vertical=False, seed=47)
    return road_damage(img, a, seed=48)


def seg_dist(x0, y0, x1, y1):
    """Distance from every pixel to segment (x0,y0)-(x1,y1)."""
    vx, vy = x1 - x0, y1 - y0
    ll = vx * vx + vy * vy
    t = np.clip(((XX - x0) * vx + (YY - y0) * vy) / ll, 0, 1)
    return np.sqrt((XX - (x0 + t * vx)) ** 2 + (YY - (y0 + t * vy)) ** 2)


def tile_road_corner():
    """Road entering the TOP edge and exiting the RIGHT edge."""
    d = np.minimum(seg_dist(S / 2, 0, S / 2, S / 2), seg_dist(S / 2, S / 2, S, S / 2))
    a = road_alpha(d)
    img = SCORCHED * (1 - a[..., None]) + ASPHALT * a[..., None]
    return road_damage(img, a, seed=49)


# ------------------------------------------------------- crater helper -----

def crater_overlay(img, cx, cy, radius, seed, rim_color, bowl=C(30, 26, 22),
                   depth=C(20, 17, 15)):
    theta_idx = ((np.arctan2(YY - cy, XX - cx) + np.pi) / (2 * np.pi) * (S - 1)).astype(int)
    ragged = 0.86 + 0.28 * fbm1(seed, beta=1.4)[theta_idx]
    rr = np.sqrt((XX - cx) ** 2 + (YY - cy) ** 2) / (radius * ragged)

    # ejecta ring streaks (outermost, faint)
    streak = fbm1(seed + 1, beta=0.9)[theta_idx]
    ej = smoothstep((streak - 0.55) / 0.25) * smoothstep((1.25 - rr) / 0.45) * (rr > 0.66)
    img = blend(img, rim_color * 0.75, 0.4 * ej)
    # raised dirt rim
    rim = smoothstep((rr - 0.48) / 0.10) * smoothstep((0.78 - rr) / 0.10)
    img = blend(img, rim_color, 0.85 * rim)
    # charred bowl with deeper center
    img = blend(img, bowl, 0.95 * smoothstep((0.56 - rr) / 0.08))
    img = blend(img, depth, 0.9 * smoothstep((0.34 - rr) / 0.12))
    return img


# ----------------------------------------------------------- PIL helpers ---

def rot_rect(cx, cy, length, width, ang):
    ca, sa = np.cos(ang), np.sin(ang)
    hx, hy = length / 2, width / 2
    pts = [(-hx, -hy), (hx, -hy), (hx, hy), (-hx, hy)]
    return [(cx + x * ca - y * sa, cy + x * sa + y * ca) for x, y in pts]


def poly_blob(rng, cx, cy, rmin, rmax, nv=7):
    angs = np.sort(rng.uniform(0, 2 * np.pi, nv))
    return [(cx + np.cos(a) * rng.uniform(rmin, rmax),
             cy + np.sin(a) * rng.uniform(rmin, rmax)) for a in angs]


def new_overlay():
    img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    return img, ImageDraw.Draw(img)


# ---------------------------------------------------------------- tiles ----

def tile_brass():
    img = SCORCHED.copy()
    dust = smoothstep((fbm(30, 1.8) - 0.60) / 0.2) * WINDOW
    img = blend(img, C(168, 163, 151), 0.4 * dust)

    ov, d = new_overlay()
    rng = np.random.default_rng(31)
    for _ in range(30):
        cx, cy = rng.uniform(24, S - 24, 2)
        ang = rng.uniform(0, np.pi)
        tone = rng.uniform(0.8, 1.15)
        col = tuple(int(v * tone) for v in (150, 122, 56)) + (255,)
        d.polygon(rot_rect(cx, cy, 7.5, 2.8, ang), fill=col,
                  outline=(84, 66, 30, 255))
    return paste_rgba(img, ov)


def tile_crater():
    return crater_overlay(SCORCHED.copy(), 128, 126, 96, 200, C(121, 103, 79))


def tile_rubble():
    img = SCORCHED.copy()
    ov, d = new_overlay()
    rng = np.random.default_rng(33)
    for _ in range(7):  # rusty rebar under the chunks
        x, y = rng.uniform(28, S - 28, 2)
        ang = rng.uniform(0, 2 * np.pi)
        pts = [(x, y)]
        for _ in range(rng.integers(2, 4)):
            ang += rng.uniform(-0.7, 0.7)
            step = rng.uniform(16, 34)
            x, y = x + np.cos(ang) * step, y + np.sin(ang) * step
            pts.append((float(np.clip(x, 18, S - 18)), float(np.clip(y, 18, S - 18))))
        d.line(pts, fill=(108, 60, 38, 255), width=2)
    for _ in range(20):
        cx, cy = rng.uniform(24, S - 24, 2)
        tone = rng.uniform(0.72, 1.12)
        fill = tuple(int(v * tone) for v in (128, 125, 117)) + (255,)
        edge = tuple(int(v * tone * 0.5) for v in (128, 125, 117)) + (255,)
        d.polygon(poly_blob(rng, cx, cy, 4, rng.uniform(7, 15)), fill=fill, outline=edge)
    return paste_rgba(img, ov)


def tile_road_crater():
    img = tile_road_v()
    # broken asphalt rim: grey slabs, not dirt
    img = crater_overlay(img, 128, 128, 86, 210, C(90, 88, 86),
                         bowl=C(34, 30, 26), depth=C(21, 18, 16))
    return img


def tile_sandbags():
    img = SCORCHED.copy()
    ov, d = new_overlay()
    rng = np.random.default_rng(35)
    rows = [(108, 0), (130, 16), (152, 0)]
    for ry, xoff in rows:
        for k in range(-1, 10):
            cx = k * 32 + 16 + xoff
            cy = ry + float(rng.uniform(-1.5, 1.5))
            tone = rng.uniform(0.82, 1.12)
            fill = tuple(int(v * tone) for v in (147, 129, 95)) + (255,)
            d.rounded_rectangle([cx - 15, cy - 9, cx + 15, cy + 9], radius=7,
                                fill=fill, outline=(62, 52, 37, 255), width=2)
            for wy in range(int(cy) - 4, int(cy) + 5, 4):  # burlap weave
                d.line([cx - 11, wy, cx + 11, wy],
                       fill=(0, 0, 0, 14), width=1)
    # bags cross the tile left-to-right: do NOT window horizontally
    arr = np.asarray(ov, np.float32)
    a = arr[..., 3] / 255.0
    ywin = smoothstep(np.minimum(YY, S - 1 - YY) / MARGIN)
    a = a * np.ones_like(ywin)  # full alpha; the band never nears top/bottom
    return img * (1 - a[..., None]) + arr[..., :3] * a[..., None]


def tile_wire():
    img = SCORCHED.copy()
    ov, d = new_overlay()
    rng = np.random.default_rng(36)
    # two sagging anchor strands, periodic in x
    for y0, amp, ph in ((114, 3.0, 0.0), (144, 3.5, 2.1)):
        pts = [(x, y0 + amp * np.sin(2 * np.pi * (3 * x / S) + ph))
               for x in range(0, S + 1, 4)]
        d.line(pts, fill=(52, 36, 26, 255), width=3)
    # the coil: overlapping rusty rings every 16px
    for k in range(-2, 18):
        cx = k * 16
        cy = 128 + float(rng.uniform(-3, 3))
        r = float(rng.uniform(20, 25))
        col = (140, 94, 62, 255) if k % 2 else (82, 54, 38, 255)
        d.ellipse([cx - r, cy - r, cx + r, cy + r], outline=col, width=3)
        for _ in range(5):  # barbs
            a = rng.uniform(0, 2 * np.pi)
            bx, by = cx + np.cos(a) * r, cy + np.sin(a) * r
            d.line([bx - 3, by - 3, bx + 3, by + 3], fill=(58, 40, 28, 255), width=2)
            d.line([bx - 3, by + 3, bx + 3, by - 3], fill=(58, 40, 28, 255), width=2)
    arr = np.asarray(ov, np.float32)
    a = arr[..., 3] / 255.0  # crosses left/right edges by design
    return img * (1 - a[..., None]) + arr[..., :3] * a[..., None]


def tile_vehicle():
    img = SCORCHED.copy()
    # soot halo under the wreck
    soot = smoothstep((0.62 - np.sqrt((XX - 128) ** 2 + (YY - 128) ** 2)
                       / (110 * (0.8 + 0.4 * fbm(50, 1.8)))) / 0.2)
    img = blend(img, C(26, 23, 21), 0.7 * soot * WINDOW)

    ov, d = new_overlay()
    rng = np.random.default_rng(51)
    # wheels poking out from under the hull
    for wx in (76, 180):
        for wy in (86, 170):
            d.rounded_rectangle([wx - 12, wy - 9, wx + 12, wy + 9], radius=5,
                                fill=(23, 21, 20, 255))
    d.rounded_rectangle([44, 92, 212, 164], radius=17,
                        fill=(45, 41, 38, 255), outline=(20, 18, 17, 255), width=2)
    for _ in range(7):  # rust eating the hull
        cx = rng.uniform(56, 200)
        cy = rng.uniform(100, 156)
        d.polygon(poly_blob(rng, cx, cy, 4, rng.uniform(7, 14)),
                  fill=(97, 60, 38, 160))
    # collapsed cabin
    d.rounded_rectangle([92, 100, 176, 156], radius=9, fill=(33, 30, 28, 255),
                        outline=(18, 16, 15, 255))
    d.polygon(poly_blob(rng, 118, 128, 8, 20, nv=9), fill=(13, 12, 11, 255))
    # burnt-open hood hole
    d.polygon(poly_blob(rng, 196, 128, 6, 15, nv=8), fill=(15, 14, 13, 255))
    d.line([60, 96, 60, 160], fill=(22, 20, 19, 255), width=2)  # door seams
    d.line([88, 96, 88, 160], fill=(22, 20, 19, 255), width=2)
    ov = ov.rotate(24, resample=Image.BICUBIC, center=(128, 128))
    return paste_rgba(img, ov)


def tile_debris():
    img = SCORCHED.copy()
    ov, d = new_overlay()
    rng = np.random.default_rng(53)
    for _ in range(4):  # bent metal sheeting: two-tone creased quads
        cx, cy = rng.uniform(46, S - 46, 2)
        ang = rng.uniform(0, np.pi)
        L, W = rng.uniform(50, 78), rng.uniform(26, 40)
        tone = rng.uniform(0.8, 1.1)
        p = rot_rect(cx, cy, L, W, ang)
        mid1 = ((p[0][0] + p[1][0]) / 2, (p[0][1] + p[1][1]) / 2)
        mid2 = ((p[2][0] + p[3][0]) / 2, (p[2][1] + p[3][1]) / 2)
        base = tuple(int(v * tone) for v in (106, 104, 100))
        d.polygon([p[0], mid1, mid2, p[3]], fill=base + (255,))
        d.polygon([mid1, p[1], p[2], mid2],
                  fill=tuple(int(v * 0.78) for v in base) + (255,))
        d.line([mid1, mid2], fill=(50, 49, 47, 255), width=1)
    for _ in range(7):  # charred beams
        cx, cy = rng.uniform(40, S - 40, 2)
        ang = rng.uniform(0, np.pi)
        L, W = rng.uniform(64, 110), rng.uniform(8, 13)
        col = (42, 33, 24, 255) if rng.random() < 0.6 else (56, 43, 30, 255)
        d.polygon(rot_rect(cx, cy, L, W, ang), fill=col, outline=(20, 16, 12, 255))
        for f in (-0.3, 0.0, 0.3):  # char striping along the grain
            x0 = cx - np.cos(ang) * L * 0.4
            y0 = cy - np.sin(ang) * L * 0.4
            x1 = cx + np.cos(ang) * L * 0.4
            y1 = cy + np.sin(ang) * L * 0.4
            off = (-np.sin(ang) * W * f, np.cos(ang) * W * f)
            d.line([x0 + off[0], y0 + off[1], x1 + off[0], y1 + off[1]],
                   fill=(16, 13, 10, 120), width=1)
    for _ in range(10):  # broken masonry
        cx, cy = rng.uniform(30, S - 30, 2)
        brick = rng.random() < 0.4
        tone = rng.uniform(0.75, 1.1)
        rgb = (121, 90, 74) if brick else (124, 121, 113)
        d.polygon(poly_blob(rng, cx, cy, 3, rng.uniform(5, 11)),
                  fill=tuple(int(v * tone) for v in rgb) + (255,),
                  outline=tuple(int(v * tone * 0.55) for v in rgb) + (255,))
    return paste_rgba(img, ov)


def ember_dots(img, seed, n, region_mask, bright=1.0):
    rng = np.random.default_rng(seed)
    for _ in range(n):
        cx, cy = rng.uniform(30, S - 30, 2)
        if region_mask[int(cy), int(cx)] < 0.3:
            continue
        r = rng.uniform(1.0, 2.6)
        halo = np.clip(1 - np.sqrt((XX - cx) ** 2 + (YY - cy) ** 2) / (r * 3), 0, 1)
        col = C(255, 168, 74) if rng.random() < 0.7 else C(255, 214, 128)
        img = blend(img, col * bright, 0.28 * halo ** 2)
        img = blend(img, col * bright, 0.95 * (halo > 0.72))
    return img


def tile_fire():
    img = SCORCHED.copy()
    rr = np.sqrt((XX - 128) ** 2 + (YY - 128) ** 2) / (95 * (0.75 + 0.5 * fbm(60, 1.9)))
    char = smoothstep((0.95 - rr) / 0.35)
    img = blend(img, C(21, 19, 17), 0.9 * char * WINDOW)

    # patchy tongues of flame with black char showing between them
    fnoise = 0.55 * fbm(61, 1.1) + 0.45 * fbm(66, 0.6)
    heat = smoothstep((char - 0.45) / 0.35) * smoothstep((fnoise - 0.52) / 0.14)
    heat = heat * (0.55 + 0.45 * fbm(62, 0.9))
    ramp_x = np.array([0.0, 0.25, 0.55, 0.8, 1.0])
    ramp = np.stack([
        np.interp(heat, ramp_x, [21, 122, 216, 255, 255]),
        np.interp(heat, ramp_x, [19, 42, 92, 150, 220]),
        np.interp(heat, ramp_x, [17, 14, 22, 44, 140]),
    ], axis=-1)
    a = np.clip(heat * 1.6, 0, 1) * 0.95 * WINDOW
    img = img * (1 - a[..., None]) + ramp * a[..., None]
    return ember_dots(img, 63, 42, char * WINDOW)


def tile_smolder():
    img = SCORCHED.copy()
    for seed, cx, cy, R in ((70, 88, 96, 64), (71, 176, 168, 58), (72, 120, 190, 40)):
        rr = np.sqrt((XX - cx) ** 2 + (YY - cy) ** 2) / (R * (0.8 + 0.4 * fbm(seed, 1.9)))
        img = blend(img, C(23, 21, 19), 0.85 * smoothstep((0.9 - rr) / 0.3) * WINDOW)
    img = ember_dots(img, 73, 26, WINDOW, bright=0.9)
    # drifting smoke wisps
    w = fbm(74, 2.0)
    stretch = fbm(75, 2.6)
    smoke = smoothstep((0.55 * w + 0.45 * stretch - 0.55) / 0.16) * WINDOW
    img = blend(img, C(158, 156, 152), 0.22 * smoke)
    img = blend(img, C(190, 188, 184), 0.12 * smoothstep((smoke - 0.5) / 0.3))
    return img


def tile_transition():
    b = smoothstep((XX - 12) / (S - 24))
    mod = (fbm(76, 1.7) - 0.5) * 0.9 * np.sin(np.pi * b)
    b = np.clip(b + mod, 0, 1)
    img = SCORCHED * (1 - b[..., None]) + ASH * b[..., None]
    # stray ash speckles reaching onto the scorched side
    spk = fbm(77, 0.5)
    img = blend(img, C(186, 182, 172),
                0.5 * (spk > 0.72) * np.sin(np.pi * b) * (b < 0.5))
    return img


# ----------------------------------------------------------------- build ---

TILE_FNS = [
    lambda: SCORCHED.copy(),  # 0 plain scorched earth
    tile_brass,               # 1 ash dust + shell casings
    tile_crater,              # 2 blast crater
    tile_rubble,              # 3 concrete rubble + rebar
    tile_road_v,              # 4 road, top-bottom
    tile_road_h,              # 5 road, left-right
    tile_road_corner,         # 6 road corner, top-right
    tile_road_crater,         # 7 road + crater
    tile_sandbags,            # 8 sandbag line, left-right
    tile_wire,                # 9 barbed wire, left-right
    tile_vehicle,             # 10 burnt-out vehicle
    tile_debris,              # 11 debris field
    tile_fire,                # 12 burning fire
    tile_smolder,             # 13 smoldering ground
    tile_ash := lambda: ASH.copy(),  # 14 ash field
    tile_transition,          # 15 scorched -> ash blend
]


def build_sheet(tiles):
    sheet = np.zeros((4 * PITCH, 4 * PITCH, 3), np.uint8)
    for i, tile in enumerate(tiles):
        r, c = divmod(i, 4)
        t8 = np.clip(tile, 0, 255).astype(np.uint8)
        padded = np.pad(t8, ((PAD, PAD), (PAD, PAD), (0, 0)), mode="wrap")
        sheet[r * PITCH:(r + 1) * PITCH, c * PITCH:(c + 1) * PITCH] = padded
    return Image.fromarray(sheet)


def build_preview(tiles):
    """Small mock arrangement to eyeball seams: roads, runs, ash edge."""
    T = [np.clip(t, 0, 255).astype(np.uint8) for t in tiles]

    def rot(idx, k=0):  # k quarter-turns clockwise as the game will draw them
        return np.rot90(T[idx], -k)

    G = 0
    lay = [
        [(5,), (5,), (7, 1), (5,), (5,), (6, 2), (15,), (14,)],
        [(1,), (2,), (G,), (3,), (G,), (4,), (15,), (14,)],
        [(8,), (8,), (8,), (10,), (G,), (7,), (15,), (14,)],
        [(G,), (11,), (G,), (12,), (13,), (4,), (15,), (14,)],
        [(9,), (9,), (9,), (G,), (1,), (4,), (15,), (14,)],
    ]
    out = np.zeros((len(lay) * S, len(lay[0]) * S, 3), np.uint8)
    for r, row in enumerate(lay):
        for c, cell in enumerate(row):
            idx, k = (cell[0], cell[1]) if len(cell) > 1 else (cell[0], 0)
            out[r * S:(r + 1) * S, c * S:(c + 1) * S] = rot(idx, k)
    return Image.fromarray(out)


def main():
    quantize = "--no-quantize" not in sys.argv
    tiles = []
    for i, fn in enumerate(TILE_FNS):
        print(f"tile {i:2d} ...", flush=True)
        tiles.append(fn())

    sheet = build_sheet(tiles)
    if quantize:
        sheet = sheet.quantize(256, method=Image.FASTOCTREE)
    OUT.parent.mkdir(parents=True, exist_ok=True)
    sheet.save(OUT, optimize=True)
    print(f"wrote {OUT} ({OUT.stat().st_size // 1024} KB)")

    PREVIEW.parent.mkdir(parents=True, exist_ok=True)
    build_preview(tiles).save(PREVIEW)
    print(f"wrote {PREVIEW}")


if __name__ == "__main__":
    main()
