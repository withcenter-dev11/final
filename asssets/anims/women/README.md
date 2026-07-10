# Valkyrie animation sources

The complete runtime action set lives here as external Mixamo clips:

- `idle.fbx` — 8 packed frames per direction
- `walk.fbx` — 12 packed frames per direction
- `run.fbx` — 12 packed frames per direction
- `attack.fbx` — 16 packed frames per direction
- `hit.fbx` — 8 packed frames per direction
- `death.fbx` — 8 packed frames per direction

`asssets/pc/women.blend` is the character mesh/material source. Its lack of NLA
tracks does not mean the animation set is missing: the render pipeline imports
these action FBXs externally and retargets them to the character armature.

The currently bundled runtime atlas is complete and can be deterministically
rebuilt without Blender using:

```bash
python3 tool/complete_women_atlas.py
```

That fallback preserves the Blender-rendered Valkyrie pixels from idle, walk,
and attack while deriving distinct run, hit, and death motion. A future full
Blender rebake should use the six FBXs above and overwrite the same
`assets/pc/women/women.{png,atlas}` outputs.
