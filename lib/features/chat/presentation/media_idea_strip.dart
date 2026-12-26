import 'package:flutter/material.dart';

import '../application/media_favorites.dart';
import '../application/media_ideas.dart';
import '../application/media_search.dart';

class MediaIdeaStrip extends StatefulWidget {
  const MediaIdeaStrip({
    super.key,
    required this.controller,
    required this.favorites,
    required this.recent,
    required this.onPick,
  });

  final TextEditingController controller;
  final MediaFavoriteStore favorites;
  final List<MediaIdea> recent;
  final ValueChanged<MediaIdea> onPick;

  @override
  State<MediaIdeaStrip> createState() => _MediaIdeaStripState();
}

class _MediaIdeaStripState extends State<MediaIdeaStrip> {
  late MediaIdeaIndex _index;
  @override
  void initState() {
    super.initState();
    _index = MediaIdeaIndex(widget.recent);
    _load();
  }

  Future<void> _load() async {
    final items = [...widget.recent];
    for (final kind in MediaSearchKind.values) {
      try {
        final results = await widget.favorites.load(kind);
        if (!mounted) return;
        for (final result in results.take(mediaFavoriteLimitPerKind)) {
          items.add((kind: kind, result: result, bytes: null, term: ''));
        }
      } catch (_) {
        // A broken local preference must never block composing or manual search.
      }
    }
    if (mounted) setState(() => _index = MediaIdeaIndex(items));
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: widget.controller,
    builder: (context, value, _) {
      if (!value.composing.isCollapsed) return const SizedBox.shrink();
      final ideas = _index.match(value.text);
      if (ideas.isEmpty) return const SizedBox.shrink();
      return SizedBox(
        key: const Key('media-ideas'),
        height: 52,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: ideas.length,
          separatorBuilder: (_, _) => const SizedBox(width: 8),
          itemBuilder: (context, i) {
            final idea = ideas[i];
            final gif = idea.kind == MediaSearchKind.gif;
            final type = gif ? 'GIF' : 'Sticker';
            final label = idea.result?.title ?? idea.term;
            final icon = Icon(
              gif ? Icons.gif_box_outlined : Icons.emoji_emotions_outlined,
              size: 21,
            );
            return Center(
              child: ActionChip(
                key: ValueKey(idea),
                tooltip: idea.result == null
                    ? 'Open $type search for $label'
                    : 'Preview $type · $label',
                avatar: idea.bytes == null
                    ? (idea.result == null
                          ? const Icon(Icons.search, size: 18)
                          : icon)
                    : ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: Image.memory(
                          idea.bytes!,
                          width: 24,
                          height: 24,
                          cacheWidth: 72,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => icon,
                        ),
                      ),
                label: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 164),
                  child: Text(
                    idea.result == null ? '$type · $label' : label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                onPressed: () {
                  if (!mounted ||
                      widget.controller.text != value.text ||
                      !_index.match(value.text).contains(idea)) {
                    return;
                  }
                  widget.onPick(idea);
                },
              ),
            );
          },
        ),
      );
    },
  );
}
