import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../application/media_ideas.dart';

Future<MediaIdea?> chooseLocalSticker(
  BuildContext context, {
  bool favorites = false,
}) => showModalBottomSheet<MediaIdea>(
  context: context,
  useSafeArea: true,
  showDragHandle: true,
  builder: (_) => _LocalStickers(favorites),
);

class _LocalStickers extends StatefulWidget {
  const _LocalStickers(this.favorites);
  final bool favorites;
  @override
  State<_LocalStickers> createState() => _LocalStickersState();
}

class _LocalStickersState extends State<_LocalStickers> {
  static const keyName = 'trace.local.sticker.favorites.v1';
  late bool favorites = widget.favorites;
  final saved = <String>{};
  bool busy = true;
  bool picked = false;
  @override
  void initState() {
    super.initState();
    _restore();
  }

  Future<void> _restore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final ids = prefs.getStringList(keyName) ?? [];
      saved.addAll(MediaIdea.values.map((e) => e.name).where(ids.contains));
    } catch (_) {
      _notice();
    }
    if (mounted) setState(() => busy = false);
  }

  void _notice() {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Local favorites unavailable.')),
      );
    }
  }

  Future<void> _toggle(MediaIdea idea) async {
    if (busy || picked) return;
    busy = true;
    final next = {...saved};
    if (!next.remove(idea.name)) next.add(idea.name);
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!await prefs.setStringList(keyName, next.toList())) {
        throw StateError('storage');
      }
      if (mounted) {
        setState(() {
          saved
            ..clear()
            ..addAll(next);
        });
      }
    } catch (_) {
      _notice();
    } finally {
      busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = MediaIdea.values
        .where((item) => !favorites || saved.contains(item.name))
        .toList();
    return Column(
      children: [
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: false, label: Text('Local stickers')),
            ButtonSegment(
              value: true,
              label: Text('Favorites'),
              icon: Icon(Icons.star_outline),
            ),
          ],
          selected: {favorites},
          onSelectionChanged: (s) => setState(() => favorites = s.single),
        ),
        const SizedBox(height: 6),
        Text(
          favorites
              ? 'Tap to send · Hold to remove'
              : 'Tap to send · Hold to favorite',
        ),
        Expanded(
          child: items.isEmpty
              ? Center(
                  child: Text(busy ? 'Loading…' : 'No local favorites yet'),
                )
              : GridView.builder(
                  padding: const EdgeInsets.all(12),
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 96,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                  ),
                  itemCount: items.length,
                  itemBuilder: (context, index) {
                    final idea = items[index];
                    return InkWell(
                      key: Key('local-sticker-${idea.name}'),
                      onTap: () {
                        if (picked ||
                            ModalRoute.of(context)?.isCurrent != true) {
                          return;
                        }
                        picked = true;
                        Navigator.pop(context, idea);
                      },
                      onLongPress: () => _toggle(idea),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Image.asset(
                            idea.thumbnail,
                            semanticLabel: idea.title,
                          ),
                          if (saved.contains(idea.name))
                            const Align(
                              alignment: Alignment.topRight,
                              child: Icon(
                                Icons.star,
                                color: Colors.amber,
                                size: 20,
                              ),
                            ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
