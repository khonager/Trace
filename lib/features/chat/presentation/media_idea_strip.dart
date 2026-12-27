import 'package:flutter/material.dart';

import '../application/media_ideas.dart';

class MediaIdeaStrip extends StatelessWidget {
  const MediaIdeaStrip({
    super.key,
    required this.controller,
    required this.recent,
    required this.onPick,
  });

  final TextEditingController controller;
  final List<MediaIdea> recent;
  final ValueChanged<MediaIdea> onPick;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: controller,
    builder: (context, value, _) {
      final ideas = mediaIdeasFor(value.text, recent: recent);
      if (ideas.isEmpty) return const SizedBox.shrink();
      return SizedBox(
        key: const Key('media-ideas'),
        height: 66,
        child: ListView.separated(
          key: ValueKey(ideas.first),
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.only(bottom: 8),
          itemCount: ideas.length,
          cacheExtent: 72,
          separatorBuilder: (_, _) => const SizedBox(width: 6),
          itemBuilder: (context, i) {
            final idea = ideas[i];
            return Semantics(
              button: true,
              label: 'Preview ${idea.title}',
              child: Material(
                clipBehavior: Clip.antiAlias,
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  key: Key('suggest-${idea.name}'),
                  onTap: () {
                    if (!context.mounted || controller.text != value.text) {
                      return;
                    }
                    onPick(idea);
                  },
                  child: Image.asset(
                    idea.thumbnail,
                    width: 58,
                    height: 58,
                    fit: BoxFit.cover,
                    excludeFromSemantics: true,
                  ),
                ),
              ),
            );
          },
        ),
      );
    },
  );
}

Future<bool> previewSticker(BuildContext context, MediaIdea idea) async =>
    await showModalBottomSheet<bool>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: Image.asset(
                  MediaQuery.disableAnimationsOf(context)
                      ? idea.thumbnail
                      : idea.animation,
                  width: 168,
                  height: 168,
                  semanticLabel: idea.title,
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  const Spacer(),
                  Flexible(
                    flex: 5,
                    child: FilledButton.icon(
                      key: const Key('send-suggested-sticker'),
                      onPressed: () => Navigator.pop(context, true),
                      icon: const Icon(Icons.send_rounded, size: 18),
                      label: const Text('Send sticker'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ) ??
    false;
