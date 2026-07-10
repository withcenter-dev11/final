#!/usr/bin/env python3
"""Complete the bundled Valkyrie atlas when Blender is unavailable.

The original women atlas contains good Blender-rendered idle/walk/attack
frames. This tool preserves those pixels and derives the three absent runtime
clips without swapping character art:

* run   — walk poses with faster forward drive, lean, and a stronger bob
* hit   — idle poses through a short directional recoil envelope
* death — idle poses progressively falling onto the ground plane

When Blender is available, `asssets/anims/women/{run,hit,death}.fbx` should be
rebaked through the full texture-packer pipeline. Until then this deterministic
completion keeps all six ActorState actions real and removes runtime fallbacks.
"""

from __future__ import annotations

import math
from dataclasses import dataclass
from pathlib import Path

from PIL import Image


ROOT = Path(__file__).resolve().parents[1]
ATLAS = ROOT / "assets/pc/women/women.atlas"
SHEET = ROOT / "assets/pc/women/women.png"
CELL = 128
PAGE_WIDTH = 8192
PADDING = 1

DIRS = [
    "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW",
    "W", "WNW", "NW", "NNW", "N", "NNE", "NE", "ENE",
]
COUNTS = {"idle": 8, "walk": 12, "attack": 16,
          "hit": 8, "death": 8, "run": 12}


@dataclass(frozen=True)
class Region:
    name: str
    index: int
    x: int
    y: int
    width: int
    height: int
    offset_x: int
    offset_y: int


def parse_regions(text: str) -> list[Region]:
    lines = text.splitlines()
    out: list[Region] = []
    i = 0
    while i + 1 < len(lines):
        if lines[i] and not lines[i][0].isspace() and lines[i + 1].strip().startswith("rotate:"):
            name = lines[i].strip()
            values: dict[str, str] = {}
            i += 1
            while i < len(lines) and lines[i][:1].isspace():
                key, value = lines[i].strip().split(":", 1)
                values[key] = value.strip()
                i += 1
            if values.get("rotate") != "false":
                raise RuntimeError("women atlas unexpectedly contains rotated regions")
            x, y = (int(v.strip()) for v in values["xy"].split(","))
            width, height = (int(v.strip()) for v in values["size"].split(","))
            offset_x, offset_y = (int(v.strip()) for v in values["offset"].split(","))
            out.append(Region(name, int(values["index"]), x, y, width,
                              height, offset_x, offset_y))
            continue
        i += 1
    return out


def unpack(sheet: Image.Image, region: Region) -> Image.Image:
    frame = Image.new("RGBA", (CELL, CELL))
    packed = sheet.crop((region.x, region.y,
                         region.x + region.width, region.y + region.height))
    top = CELL - region.offset_y - region.height
    frame.alpha_composite(packed, (region.offset_x, top))
    return frame


def direction_vector(label: str) -> tuple[float, float]:
    angle = DIRS.index(label) * math.tau / len(DIRS)
    return math.cos(angle), math.sin(angle)


def transformed(frame: Image.Image, *, scale: float = 1.0,
                angle: float = 0.0, shift_x: float = 0.0,
                ground_y: float = 109.0) -> Image.Image:
    bbox = frame.getbbox()
    if bbox is None:
        return frame.copy()
    sprite = frame.crop(bbox)
    size = (max(1, round(sprite.width * scale)),
            max(1, round(sprite.height * scale)))
    sprite = sprite.resize(size, Image.Resampling.BICUBIC)
    if abs(angle) > 1e-6:
        sprite = sprite.rotate(angle, Image.Resampling.BICUBIC, expand=True)

    original_center = (bbox[0] + bbox[2]) / 2
    x = round(original_center + shift_x - sprite.width / 2)
    y = round(ground_y - sprite.height)
    result = Image.new("RGBA", (CELL, CELL))
    result.alpha_composite(sprite, (x, y))
    return result


def derive_run(base: Image.Image, label: str, index: int) -> Image.Image:
    dx, _ = direction_vector(label)
    phase = math.tau * index / COUNTS["run"]
    return transformed(
        base,
        scale=1.035 + 0.018 * math.sin(phase),
        angle=-dx * 3.5,
        shift_x=dx * 3.0,
        ground_y=109 - abs(math.sin(phase)) * 3.0,
    )


def derive_hit(base: Image.Image, label: str, index: int) -> Image.Image:
    dx, _ = direction_vector(label)
    envelope = (0.0, 0.45, 1.0, 0.82, 0.58, 0.34, 0.14, 0.0)[index]
    return transformed(
        base,
        scale=1.0 - envelope * 0.035,
        angle=dx * 7.0 * envelope,
        shift_x=-dx * 7.0 * envelope,
        ground_y=109 + envelope * 2.0,
    )


def derive_death(base: Image.Image, label: str, index: int) -> Image.Image:
    dx, _ = direction_vector(label)
    t = index / (COUNTS["death"] - 1)
    progress = t * t * (3 - 2 * t)
    side = 1.0 if dx >= 0 else -1.0
    return transformed(
        base,
        scale=1.0 - progress * 0.12,
        angle=side * 88.0 * progress,
        shift_x=-side * 5.0 * progress,
        ground_y=109 + progress * 5.0,
    )


def build_frames(source: dict[tuple[str, str, int], Image.Image]) -> dict[tuple[str, str, int], Image.Image]:
    frames = dict(source)
    for label in DIRS:
        for index in range(COUNTS["run"]):
            frames[("run", label, index)] = derive_run(
                source[("walk", label, index)], label, index)
        for index in range(COUNTS["hit"]):
            frames[("hit", label, index)] = derive_hit(
                source[("idle", label, index)], label, index)
        for index in range(COUNTS["death"]):
            frames[("death", label, index)] = derive_death(
                source[("idle", label, index)], label, index)
    return frames


def pack(frames: dict[tuple[str, str, int], Image.Image]) -> tuple[Image.Image, list[Region]]:
    x = y = PADDING
    row_height = CELL
    placements: list[tuple[Region, Image.Image]] = []
    for action in COUNTS:
        for label in DIRS:
            for index in range(COUNTS[action]):
                frame = frames[(action, label, index)]
                bbox = frame.getbbox() or (0, 0, 1, CELL)
                left, _, right, _ = bbox
                width = max(1, right - left)
                if x + width + PADDING > PAGE_WIDTH:
                    x = PADDING
                    y += row_height + PADDING
                region = Region(f"{action}_{label}", index, x, y, width,
                                CELL, left, 0)
                placements.append((region, frame.crop((left, 0, right, CELL))))
                x += width + PADDING

    page_height = y + row_height + PADDING
    sheet = Image.new("RGBA", (PAGE_WIDTH, page_height))
    for region, packed in placements:
        sheet.alpha_composite(packed, (region.x, region.y))
    return sheet, [region for region, _ in placements]


def atlas_text(sheet: Image.Image, regions: list[Region]) -> str:
    lines = [
        "women.png",
        f"size: {sheet.width}, {sheet.height}",
        "format: RGBA8888",
        "filter: Nearest, Nearest",
        "repeat: none",
        *(f"laryen.actionScale.{action}: 1" for action in COUNTS),
    ]
    for r in regions:
        lines.extend([
            r.name,
            "  rotate: false",
            f"  xy: {r.x}, {r.y}",
            f"  size: {r.width}, {r.height}",
            f"  orig: {CELL}, {CELL}",
            f"  offset: {r.offset_x}, {r.offset_y}",
            f"  index: {r.index}",
        ])
    return "\n".join(lines) + "\n"


def main() -> None:
    original_sheet = Image.open(SHEET).convert("RGBA")
    regions = parse_regions(ATLAS.read_text())
    source: dict[tuple[str, str, int], Image.Image] = {}
    for region in regions:
        action, label = region.name.split("_", 1)
        if action in ("idle", "walk", "attack"):
            source[(action, label, region.index)] = unpack(original_sheet, region)

    expected = sum(COUNTS[action] * len(DIRS)
                   for action in ("idle", "walk", "attack"))
    if len(source) != expected:
        raise RuntimeError(f"expected {expected} canonical frames, found {len(source)}")

    completed = build_frames(source)
    packed_sheet, packed_regions = pack(completed)
    packed_sheet.save(SHEET, optimize=True)
    ATLAS.write_text(atlas_text(packed_sheet, packed_regions))
    print(f"completed women atlas: {len(packed_regions)} frames, "
          f"{packed_sheet.width}x{packed_sheet.height}")


if __name__ == "__main__":
    main()
