#!/usr/bin/env bash
# Preflight for the Blender → sprite-atlas art pipeline.
#
#   tool/preflight_render.sh [output_dir] [model.blend]
#
# Validates everything that commonly breaks batch renders BEFORE you spend
# minutes rendering 16 directions × N actions:
#   1. blender is installed and on PATH
#   2. the output directory exists and is actually writable (touch test)
#   3. the output path is sane (short, no spaces — both break some pipelines)
#   4. the target volume has enough free space (full disks abort mid-batch)
#   5. optional: a REAL 1-frame smoke render of the given .blend
#
# Exit code 0 = safe to batch render. Anything else: fix the printed issue.

set -u
OUT="${1:-./assets}"
BLEND="${2:-}"

pass=0; fail=0
ok()   { echo "  ✓ $1"; pass=$((pass+1)); }
bad()  { echo "  ✗ $1"; fail=$((fail+1)); }
warn() { echo "  ! $1"; }

echo "── render preflight ─────────────────────────────"

# 1. Blender available?
if command -v blender >/dev/null 2>&1; then
  ok "blender found: $(command -v blender) ($(blender --version 2>/dev/null | head -1))"
else
  bad "blender is NOT on PATH — install it (brew install --cask blender) or add it:
      export PATH=\"/Applications/Blender.app/Contents/MacOS:\$PATH\""
fi

# 2. Output dir exists + writable (touch test, not just permission bits).
mkdir -p "$OUT" 2>/dev/null
if [ -d "$OUT" ]; then
  probe="$OUT/.write_probe_$$"
  if touch "$probe" 2>/dev/null; then
    rm -f "$probe"
    ok "output dir exists and is writable: $OUT"
  else
    bad "output dir exists but is NOT writable: $OUT"
  fi
else
  bad "could not create output dir: $OUT"
fi

# 3. Path sanity: length and spaces.
ABS_OUT="$(cd "$OUT" 2>/dev/null && pwd || echo "$OUT")"
if [ ${#ABS_OUT} -gt 140 ]; then
  warn "output path is ${#ABS_OUT} chars — long paths break some exporters; prefer something like /Volumes/T7/render_out"
else
  ok "output path length OK (${#ABS_OUT} chars)"
fi
case "$ABS_OUT" in
  *" "*) warn "output path contains spaces — quote everything, or use a space-free path" ;;
  *) ok "output path has no spaces" ;;
esac

# 4. Free space on the output volume AND on the system temp volume.
free_gb() { df -g "$1" 2>/dev/null | awk 'NR==2 {print $4}'; }
OUT_FREE="$(free_gb "$ABS_OUT")"
TMP_FREE="$(free_gb "${TMPDIR:-/tmp}")"
if [ -n "$OUT_FREE" ] && [ "$OUT_FREE" -ge 2 ]; then
  ok "output volume free space: ${OUT_FREE} GiB"
else
  bad "output volume has only ${OUT_FREE:-?} GiB free — batch renders will die with ENOSPC"
fi
if [ -n "$TMP_FREE" ] && [ "$TMP_FREE" -ge 1 ]; then
  ok "temp volume free space: ${TMP_FREE} GiB"
else
  bad "system temp volume (${TMPDIR:-/tmp}) has only ${TMP_FREE:-?} GiB free —
      Blender writes intermediates there and WILL fail. Free up the system disk first."
fi

# 5. Optional single-frame smoke render.
if [ -n "$BLEND" ]; then
  if [ ! -f "$BLEND" ]; then
    bad "blend file not found: $BLEND"
  elif command -v blender >/dev/null 2>&1; then
    echo "  … smoke-rendering 1 frame of $(basename "$BLEND") (this may take ~30s)"
    SMOKE_OUT="$ABS_OUT/preflight_smoke"
    mkdir -p "$SMOKE_OUT"
    if blender -b "$BLEND" -E BLENDER_EEVEE_NEXT -o "$SMOKE_OUT/frame_####" \
         -F PNG -f 1 >/dev/null 2>&1 \
       || blender -b "$BLEND" -E BLENDER_EEVEE -o "$SMOKE_OUT/frame_####" \
         -F PNG -f 1 >/dev/null 2>&1; then
      if ls "$SMOKE_OUT"/frame_*.png >/dev/null 2>&1; then
        ok "1-frame smoke render succeeded → $SMOKE_OUT/"
      else
        bad "blender exited OK but produced no PNG — check the scene's camera/output settings"
      fi
    else
      bad "smoke render failed — run without redirection to see Blender's error:
      blender -b \"$BLEND\" -o \"$SMOKE_OUT/frame_####\" -F PNG -f 1"
    fi
  else
    warn "skipping smoke render (blender missing)"
  fi
else
  warn "no .blend given — pass one to also smoke-test an actual render, e.g.:
      tool/preflight_render.sh ./assets \"asssets/pc/women.blend\""
fi

echo "─────────────────────────────────────────────────"
if [ $fail -eq 0 ]; then
  echo "✅ preflight passed ($pass checks) — safe to batch render"
  exit 0
else
  echo "❌ $fail issue(s) found — fix before batch rendering"
  exit 1
fi
