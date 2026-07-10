# 🎯 Gun Arena

A **2.5D multiplayer action-RPG arena**, built with **Flutter + [Flame](https://flame-engine.org/)**.

Characters persist XP, levels, increasing HP and weapon damage, gold, and
health potions across sessions. Level-scaled mobs, harder world zones, timed
bosses, loot drops, safe zones, and walk-on portals form the first MMORPG
progression loop on top of the real-time gunplay.
Each level also grants attribute points for a character build: Damage,
Vitality, Endurance (sprint stamina), or Agility (movement speed).
The starter Arena trains levels 1–3; its eastern portal unlocks the level 4–7
Outlands once a character reaches level 4.

Players connect to a shared authoritative server and enter a **continuous MMO
world**: there are no rounds, score limits, intermissions, or automatic world
resets. WASD to move, mouse to aim, click/hold to spray a rifle — with muzzle
flashes, neon tracers, kinetic impact debris, hitmarkers, directional damage
indicators, kill banners with streaks, damage
vignette, camera recoil punch + screen shake, spawn protection bubbles, a
global online killboard (level, kills, deaths, and gold across every zone), and a
fully **procedurally generated soundscape** (gunfire, footsteps, hitmarkers,
reload, kill stings, ambient loop — all synthesized by `tool/gen_sfx.dart`, no
downloaded assets). The world renders through a true 2:1 isometric projection:
diamond terrain, two-face extruded cover, projected aiming, upright billboard
operators, ground shadows, and foreground depth sorting.

---

## Quick start (macOS desktop)

Two terminals.

**1 — start the game server:**

```bash
dart run bin/server.dart          # listens on ws://localhost:8080
```

**2 — run the game client:**

```bash
flutter run -d macos              # or: -d chrome
```

In the lobby, pick a callsign, leave the server as `ws://localhost:8080`, and
hit **DEPLOY**. To play multiplayer, launch the client again (another window, or
`flutter run -d chrome`) pointing at the **same** server — everyone in the same
server shares the arena.

> Playing across machines? Start the server on one host and have others connect
> to `ws://<that-host-ip>:8080`.

### Controls

| Action | Input |
| --- | --- |
| Move | `W` `A` `S` `D` / arrow keys |
| Aim | Mouse |
| Fire | Left-click / hold (auto-fire) |
| Sprint | `Shift` |
| Reload | `R` (auto-reloads when empty) |
| Use health potion | `Q` |
| Buy potion for 25 gold (inside a safe zone) | `E` |
| Open character attributes | `C` |

---

## Architecture

Movement is **client-authoritative** (instant, low-latency feel); everything
that can affect another player — line-of-sight, damage, kills, respawns, spawn
protection, and persistent progression — is resolved **on the server**, so a
client can't fake a kill. Zones, mobs, bosses, and session counters continue
without round boundaries or automatic resets.

Remote players are rendered ~120 ms in the past, interpolating between two
real snapshots (`GameConfig.interpDelay`), which turns 20 Hz updates into
jitter-free motion. If the connection drops, the client auto-reconnects with
backoff (1/2/3/5/8 s); ping (RTT) is measured every 2 s and shown in the HUD.

```
┌──────────────────────────┐         WebSocket          ┌───────────────────────────┐
│  Flutter + Flame client   │  ◀── snapshot 20Hz ──────  │  Authoritative Dart server │
│                           │                            │   bin/server.dart          │
│  ArenaGame (FlameGame)    │  ──── input / fire ─────▶   │   lib/server/game_server   │
│   • camera + screen shake │                            │    • hitscan + wall cover  │
│   • players (local+remote)│  ◀── fire / hit / kill ──   │    • hp / deaths / scoring │
│   • shooting FX           │  ◀── respawn / leave ────   │    • timed respawns        │
└──────────────────────────┘                            └───────────────────────────┘
                     shared wire protocol: lib/net/protocol.dart
```

- **`lib/net/protocol.dart`** — pure-Dart tunables + message codecs, shared by
  *both* the client and the server (no Flutter/`dart:io`), so they can never
  disagree on the rules.
- **`lib/server/game_server.dart`** — the authoritative simulation. Broadcasts a
  world snapshot every tick; resolves each shot with a ray-vs-player hitscan that
  respects wall cover (ray-vs-AABB).
- **`lib/net/net_client.dart`** — thin WebSocket wrapper with typed callbacks and
  input throttling.
- **`lib/game/arena_game.dart`** — the `FlameGame`: input, camera (manual follow
  with world-bounds clamping + trauma-based shake), the shooting pipeline
  (fire-rate, ammo, reload, spread), and all networking wiring.
- **`lib/game/components/`** — `Ground` (tiled floor), `Obstacle` (extruded 2.5D
  cover walls with depth sorting), `PlayerComponent` (operator body + rotating
  rifle, health bar, recoil, hit flash, death, remote interpolation).
- **`lib/game/effects/`** — `MuzzleFlashFX`, `BulletTracerFX`, `SparkSpatterFX`
  (gravity-arced impact debris), `FloatingText` (damage numbers).
- **`lib/ui/`** — lobby (`menu_screen`), game host (`game_screen`), and HUD
  (health, ammo, score, kill feed, crosshair, respawn + connection overlays).

---

## Verify it works

```bash
flutter analyze                 # static analysis — clean
flutter test                    # widget + Flame FX lifecycle tests
dart run tool/mp_smoke.dart     # headless end-to-end multiplayer test:
                                # join → move → shoot → hit → kill → respawn →
                                # leave, plus continuous-world checks (spawn
                                # protection and no round/reset boundaries)
dart run tool/bot_match.dart    # automated PLAYTEST: 4 bots fight through the
                                # real server; prints accuracy, TTK, kills/min
                                # so balance tuning is data-driven
```

`tool/mp_smoke.dart` is the fastest way to confirm the whole networked game loop
without a GPU — no window, no build, ~15s. A recent bot-match baseline:
**22.5% accuracy, 3.9s avg TTK, 24 kills/min** with 4 bots — inside the fair
band for an arena shooter (rules of thumb printed by the tool).

## Sound

All audio is **synthesized from code** — `tool/gen_sfx.dart` writes the WAVs
under `assets/audio/`: rotating close/distant rifle reports, hitmarker, hurt
thud, dry-fire, reload, footsteps, death/respawn/kill stings, and a seamless
ambient loop. Regenerate (or re-tune the synthesis) any time:

```bash
flutter pub run tool/gen_sfx.dart
```

Playback goes through `flame_audio` with AudioPools for the rapid-fire sounds;
every call is fail-safe, so a missing audio device never crashes the game.

## Art pipeline preflight

Before batch-rendering sprites out of Blender, run:

```bash
tool/preflight_render.sh ./assets "asssets/pc/women.blend"
```

It verifies blender is on PATH, the output dir is **actually writable** (touch
test), the path is short and space-free, both the output volume **and the
system temp volume** have free space (a full system disk kills renders with
ENOSPC mid-batch — the most common "write-path" failure), and finally does a
real 1-frame smoke render before you commit to 16 directions × N actions.

---

## Assets → Sprites (2.5D upgrade path)

`asssets/` holds the raw 3D sources: player characters, monsters/bosses,
weapons, and external action clips. `asssets/anims/women/` contains the complete
Valkyrie set (`idle`, `walk`, `run`, `attack`, `hit`, `death`) as Mixamo FBXs;
the `.blend` is the mesh/material source and does not need duplicate NLA strips.

The game loads 16-direction packed atlases from `assets/pc/…`. The bundled
Valkyrie atlas explicitly contains all six runtime actions. On a machine
without Blender, its deterministic completion pass can be regenerated with:

```bash
python3 tool/complete_women_atlas.py
```

When Blender is available, the external FBXs can replace that derived pass via
the full texture-packer pipeline without changing networking or gameplay.

---

## Tuning

All gameplay numbers live in one place — `GameConfig` in
`lib/net/protocol.dart` (world size, move/sprint speed, level growth, damage,
loot, potions, fire rate, magazine, reload, respawn delay, tick rate, and the
cover-wall layout). Both sides read them, so edits stay consistent across
client and server.
