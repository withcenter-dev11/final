/// Lobby character selector: one card per playable skin in [Characters.all],
/// previewed with its packed atlas' live idle animation. Skins whose atlas
/// isn't bundled yet (still in the packing pipeline) render locked, so the
/// roster can grow just by packing a new `assets/pc/<id>/` atlas.
library;

import 'package:flame/sprite.dart' show SpriteAnimation, SpriteAnimationTicker;
import 'package:flame/widgets.dart';
// Flutter's material re-exports its own `Characters` (grapheme clusters),
// which collides with the protocol's character roster — hide it.
import 'package:flutter/material.dart' hide Characters;

import '../game/render/actor_animation_set.dart';
import '../net/protocol.dart';

/// Display metadata per character id (ids come from [Characters.all]).
class CharacterInfo {
  const CharacterInfo(this.id, this.displayName, this.tagline);

  final String id;
  final String displayName;
  final String tagline;

  static const List<CharacterInfo> roster = [
    CharacterInfo('male', 'RANGER', 'Assault rifle operator'),
    CharacterInfo('women', 'VALKYRIE', 'Recon rifle operator'),
  ];
}

class CharacterSelect extends StatefulWidget {
  const CharacterSelect({
    super.key,
    required this.selected,
    required this.onSelect,
  });

  final String selected;
  final ValueChanged<String> onSelect;

  @override
  State<CharacterSelect> createState() => _CharacterSelectState();
}

class _CharacterSelectState extends State<CharacterSelect> {
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    // Failures are swallowed per kind inside preload; a kind without a
    // loaded atlas simply shows as locked below.
    ActorAnimationSet.preload(Characters.all).then((_) {
      if (mounted) setState(() => _loaded = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(left: 4, bottom: 8),
          child: Text(
            'OPERATOR',
            style: TextStyle(
              color: Color(0xFF7FA6C9),
              fontSize: 12,
              fontWeight: FontWeight.w600,
              letterSpacing: 2,
            ),
          ),
        ),
        Row(
          children: [
            for (final info in CharacterInfo.roster) ...[
              Expanded(child: _card(info)),
              if (info != CharacterInfo.roster.last) const SizedBox(width: 12),
            ],
          ],
        ),
      ],
    );
  }

  Widget _card(CharacterInfo info) {
    final set = _loaded ? ActorAnimationSet.byKind[info.id] : null;
    final unlocked = set != null;
    final selected = widget.selected == info.id;

    return GestureDetector(
      onTap: unlocked ? () => widget.onSelect(info.id) : null,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        height: 172,
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: selected ? const Color(0x33FF7043) : const Color(0x33101826),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? const Color(0xFFFF7043) : const Color(0x33FFFFFF),
            width: selected ? 2 : 1,
          ),
          boxShadow: selected
              ? [
                  BoxShadow(
                    color: const Color(0xFFFF7043).withValues(alpha: 0.25),
                    blurRadius: 16,
                  ),
                ]
              : const [],
        ),
        child: Column(
          children: [
            Expanded(
              child: unlocked
                  ? _AnimatedIdlePreview(set: set)
                  : const Opacity(
                      opacity: 0.35,
                      child: Icon(
                        Icons.lock_outline,
                        size: 42,
                        color: Color(0xFF7FA6C9),
                      ),
                    ),
            ),
            const SizedBox(height: 6),
            Text(
              info.displayName,
              style: TextStyle(
                color: unlocked ? Colors.white : const Color(0x807FA6C9),
                fontSize: 14,
                fontWeight: FontWeight.w800,
                letterSpacing: 2,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              unlocked ? info.tagline : 'IN PRODUCTION',
              style: TextStyle(
                color: unlocked
                    ? const Color(0x99CFE0F0)
                    : const Color(0x667FA6C9),
                fontSize: 10,
                letterSpacing: unlocked ? 0 : 1.5,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The character's idle clip, facing the camera (south), looping forever.
class _AnimatedIdlePreview extends StatefulWidget {
  const _AnimatedIdlePreview({required this.set});

  final ActorAnimationSet set;

  @override
  State<_AnimatedIdlePreview> createState() => _AnimatedIdlePreviewState();
}

class _AnimatedIdlePreviewState extends State<_AnimatedIdlePreview> {
  SpriteAnimation? _animation;
  SpriteAnimationTicker? _ticker;

  @override
  void initState() {
    super.initState();
    _animation = widget.set.getDir16(
      ActorState.idle,
      4,
    ); // 4 = S, camera-facing
    _ticker = _animation?.createTicker();
  }

  @override
  Widget build(BuildContext context) {
    final animation = _animation;
    final ticker = _ticker;
    if (animation == null || ticker == null) {
      return const Icon(Icons.person, size: 42, color: Color(0xFF7FA6C9));
    }
    return SpriteAnimationWidget(
      animation: animation,
      animationTicker: ticker,
      anchor: Anchor.center,
    );
  }
}
