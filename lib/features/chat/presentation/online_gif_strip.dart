import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../application/gif_suggestions.dart';

// MemoryImage normally registers its bytes in Flutter's global image cache.
// Only keep this codec alive while it is displayed.
class TransientGif extends MemoryImage {
  const TransientGif(super.bytes);

  @override
  void resolveStreamForKey(
    ImageConfiguration configuration,
    ImageStream stream,
    MemoryImage key,
    ImageErrorListener handleError,
  ) {
    if (stream.completer == null) {
      stream.setCompleter(
        loadImage(key, PaintingBinding.instance.instantiateImageCodecWithSize),
      );
    }
  }
}

Widget giphyAttribution() => ColoredBox(
  color: Colors.white,
  child: Image.asset(
    'assets/powered-by-giphy.png',
    width: 110,
    height: 24,
    semanticLabel: 'Powered by GIPHY',
  ),
);

class OnlineGifStrip extends StatefulWidget {
  const OnlineGifStrip({
    super.key,
    required this.source,
    required this.stickers,
    required this.controller,
    required this.edits,
    required this.manualPickerOpen,
    required this.onSend,
    required this.replaceable,
  });

  final GifSuggestions source;
  final bool stickers;
  final TextEditingController controller;
  final Listenable edits;
  final ValueNotifier<bool> manualPickerOpen;
  final ValueChanged<Uint8List> onSend;
  final bool Function() replaceable;

  @override
  State<OnlineGifStrip> createState() => _OnlineGifStripState();
}

class _OnlineGifStripState extends State<OnlineGifStrip>
    with WidgetsBindingObserver {
  Timer? _timer;
  GifRequest? _request;
  int _generation = 0;
  String? _last;
  String? _displayed;
  String? _editing;
  List<GifChoice> _results = const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.edits.addListener(_edited);
    widget.manualPickerOpen.addListener(_invalidate);
    widget.controller.addListener(_draftChanged);
  }

  void _draftChanged() {
    final query = suggestionQuery(widget.controller.text);
    if (query == null) {
      _invalidate();
      return;
    }
    if (query == _editing) return;
    _editing = query;
    final displayed = _displayed;
    if (displayed != null && relatedGifQueries(displayed, query)) {
      // Cancel obsolete network work independently of the visible row.
      _cancelSearch();
      _last = displayed;
      return;
    }
    _invalidate();
    _editing = query;
  }

  void _cancelSearch() {
    _generation++;
    _timer?.cancel();
    _request?.close();
    _request = null;
    _last = null;
  }

  void _invalidate() {
    _cancelSearch();
    _displayed = null;
    _editing = null;
    if (_results.isNotEmpty) setState(() => _results = const []);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _invalidate();
  }

  @override
  void dispose() {
    widget.edits.removeListener(_edited);
    widget.manualPickerOpen.removeListener(_invalidate);
    widget.controller.removeListener(_draftChanged);
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _request?.close();
    super.dispose();
  }

  bool _visible(int generation) =>
      mounted &&
      generation == _generation &&
      !widget.manualPickerOpen.value &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      ModalRoute.of(context)?.isCurrent == true &&
      TickerMode.valuesOf(context).enabled;

  // The edit signal comes from the text field, never from restored drafts,
  // switching rooms, opening settings or rebuilding the chat.
  void _edited() {
    if (widget.manualPickerOpen.value) {
      return;
    }
    _timer?.cancel();
    final generation = _generation;
    final boundary = RegExp(r'[\s.!?,;:。！？]$').hasMatch(widget.controller.text);
    _timer = Timer(
      Duration(milliseconds: boundary ? 350 : 600),
      () => _search(generation),
    );
  }

  Future<void> _search(int generation) async {
    if (!_visible(generation)) {
      return;
    }
    // Android keyboards can leave the final word composing during a pause.
    // The user's edit and debounce, not an IME commit, start the search.
    final value = widget.controller.value;
    if (!value.selection.isCollapsed) {
      return;
    }
    final query = suggestionQuery(value.text);
    if (query == null || query == _last) {
      return;
    }
    _last = query;
    final request = _request = widget.source.request();
    final choices = await widget.source.search(
      request,
      query,
      stickers: widget.stickers,
    );
    if (!_visible(generation)) {
      return;
    }
    final delay = request.retryAfter;
    if (delay != null) {
      _last = null;
      _timer = Timer(delay, () => _search(generation));
    } else {
      _displayed = choices.isEmpty ? null : query;
      setState(() => _results = choices);
    }
  }

  Future<void> _preview(GifChoice choice) async {
    if (!_results.contains(choice)) {
      return;
    }
    _cancelSearch();
    _last = _displayed;
    final generation = _generation;
    final request = _request = widget.source.request();
    final bytes = widget.source.original(request, choice);
    final selected = await showModalBottomSheet<Uint8List>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              giphyAttribution(),
              if (choice.creator.isNotEmpty)
                Text(
                  '@${choice.creator}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              FutureBuilder<Uint8List?>(
                future: bytes,
                builder: (context, snapshot) {
                  final data = snapshot.data;
                  if (data == null) {
                    return Padding(
                      padding: const EdgeInsets.all(28),
                      child: snapshot.connectionState == ConnectionState.done
                          ? const Text('GIF unavailable')
                          : const CircularProgressIndicator(),
                    );
                  }
                  return Image(
                    image: TransientGif(data),
                    height: 184,
                    fit: BoxFit.contain,
                    semanticLabel: choice.title,
                    errorBuilder: (_, _, _) => const Text('GIF unavailable'),
                    frameBuilder: (context, child, frame, _) => Column(
                      children: [
                        child,
                        FilledButton.icon(
                          key: const Key('send-online-gif'),
                          onPressed: frame == null
                              ? null
                              : () => Navigator.pop(context, data),
                          icon: const Icon(Icons.send_rounded),
                          label: Text(
                            widget.replaceable()
                                ? 'Replace draft and send'
                                : widget.stickers
                                ? 'Send sticker'
                                : 'Send GIF',
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
            ],
          ),
        ),
      ),
    );
    request.close();
    if (mounted &&
        generation == _generation &&
        selected != null &&
        _results.contains(choice)) {
      _invalidate();
      widget.onSend(selected);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_results.isEmpty) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Align(alignment: Alignment.centerLeft, child: giphyAttribution()),
        SizedBox(
          height: 66,
          child: ListView.separated(
            key: const Key('online-gifs'),
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.only(bottom: 8),
            itemCount: _results.length,
            separatorBuilder: (_, _) => const SizedBox(width: 6),
            itemBuilder: (context, i) {
              final item = _results[i];
              return ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: InkWell(
                  key: Key('online-gif-$i'),
                  onTap: () => _preview(item),
                  child: Image(
                    image: TransientGif(item.still),
                    width: 78,
                    height: 58,
                    semanticLabel: item.title,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => const SizedBox(
                      width: 78,
                      child: Icon(Icons.broken_image_outlined),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
