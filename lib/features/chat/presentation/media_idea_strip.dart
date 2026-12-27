import 'package:flutter/material.dart';

import '../application/media_ideas.dart';

Future<MediaIdea?> chooseLocalSticker(BuildContext context) =>
    showModalBottomSheet<MediaIdea>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => GridView.builder(
        padding: const EdgeInsets.all(12),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 96,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
        ),
        itemCount: MediaIdea.values.length,
        itemBuilder: (context, index) {
          final idea = MediaIdea.values[index];
          return InkWell(
            key: Key('local-sticker-${idea.name}'),
            onTap: () => Navigator.pop(context, idea),
            child: Image.asset(idea.thumbnail, semanticLabel: idea.title),
          );
        },
      ),
    );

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
