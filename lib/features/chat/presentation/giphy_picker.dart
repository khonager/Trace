import 'dart:async';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:giphy_flutter_sdk/dto/giphy_content_request.dart';
import 'package:giphy_flutter_sdk/dto/giphy_media_type.dart';
import 'package:giphy_flutter_sdk/dto/giphy_rating.dart';
import 'package:giphy_flutter_sdk/dto/giphy_theme.dart';
import 'package:giphy_flutter_sdk/giphy_grid_view.dart';
import 'package:http/http.dart' as http;

import 'online_gif_strip.dart';

enum StudioMode { text, emoji, gif, sticker }

typedef StudioMedia = ({String url, String creator});
typedef StudioResult = ({Uint8List bytes, bool sticker});

class GiphyStudio {
  static final device = GiphyStudio();
  static const _platformKeys = {
    TargetPlatform.android: String.fromEnvironment(
      'TRACE_GIPHY_SDK_ANDROID_KEY',
    ),
    TargetPlatform.iOS: String.fromEnvironment('TRACE_GIPHY_SDK_IOS_KEY'),
  };

  String get _key =>
      kIsWeb ? '' : _platformKeys[defaultTargetPlatform]?.trim() ?? '';
  bool get available =>
      _key.isNotEmpty &&
      !const [
        String.fromEnvironment('TRACE_GIPHY_SUGGESTIONS_ANDROID_KEY'),
        String.fromEnvironment('TRACE_GIPHY_SUGGESTIONS_IOS_KEY'),
        String.fromEnvironment('TRACE_GIPHY_API_KEY'),
      ].contains(_key);

  bool _ready = false;

  Future<void> initialize() async {
    if (!available) {
      throw StateError('GIPHY unavailable');
    }
    if (_ready) {
      return;
    }
    // Plugin 2.0.1 declares the Dart cache size as double but the native
    // Android channel reads Int. Send integer zero and await native readiness.
    await const MethodChannel('com.giphyfluttersdk')
        .invokeMethod<void>('configure', {
          'apiKey': _key,
          'verificationMode': false,
          'videoCacheMaxBytes': 0,
        })
        .timeout(const Duration(seconds: 8));
    _ready = true;
  }

  Widget grid(
    BuildContext context,
    GiphyContentRequest request,
    ValueChanged<StudioMedia> onPick,
  ) => GiphyGridView(
    key: ObjectKey(request),
    content: request,
    theme: Theme.of(context).brightness == Brightness.dark
        ? GiphyTheme.dark()
        : GiphyTheme.light(),
    cellPadding: 5,
    onMediaSelect: (media) => onPick((
      url: media.images.original?.gifUrl ?? '',
      creator: media.user?.username ?? '',
    )),
  );

  http.Client client() => http.Client();
}

class StudioScope extends InheritedWidget {
  const StudioScope({super.key, required this.studio, required super.child});
  final GiphyStudio studio;
  static GiphyStudio of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<StudioScope>()?.studio ??
      GiphyStudio.device;
  @override
  bool updateShouldNotify(StudioScope oldWidget) => studio != oldWidget.studio;
}

Future<StudioResult?> openStudio(
  BuildContext context,
  String draft,
  bool Function() active,
  bool replace, {
  StudioMode mode = StudioMode.text,
  ValueChanged<String>? onOtherSources,
}) async {
  final studio = StudioScope.of(context);
  if (!studio.available) {
    return null;
  }
  if (!context.mounted || !active()) return null;
  return Navigator.of(context).push<StudioResult>(
    MaterialPageRoute(
      builder: (_) => _Studio(
        studio: studio,
        draft: draft,
        active: active,
        replace: replace,
        initialMode: mode,
        onOtherSources: onOtherSources,
      ),
    ),
  );
}

class _Studio extends StatefulWidget {
  const _Studio({
    required this.studio,
    required this.draft,
    required this.active,
    required this.replace,
    required this.initialMode,
    this.onOtherSources,
  });
  final GiphyStudio studio;
  final String draft;
  final bool replace;
  final bool Function() active;
  final StudioMode initialMode;
  final ValueChanged<String>? onOtherSources;
  @override
  State<_Studio> createState() => _StudioState();
}

class _StudioState extends State<_Studio> {
  late final _query = TextEditingController(
    text: widget.draft.characters.take(50).toString(),
  );
  late final Future<void> _ready = widget.studio.initialize();
  late StudioMode _mode = widget.initialMode;
  GiphyContentRequest? _request;
  http.Client? _client;
  bool _preview = false;

  @override
  void initState() {
    super.initState();
    _request = _initialRequest(_mode);
  }

  @override
  void dispose() {
    _client?.close();
    _query.dispose();
    super.dispose();
  }

  void _modeChanged(StudioMode mode) {
    if (mode == _mode || !widget.active()) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _mode = mode;
      _request = _initialRequest(mode);
    });
  }

  GiphyContentRequest? _initialRequest(StudioMode mode) =>
      mode != StudioMode.emoji && _query.text.trim().isNotEmpty
      ? null
      : switch (mode) {
          StudioMode.text => null,
          StudioMode.emoji => const GiphyContentRequest(
            mediaType: GiphyMediaType.emoji,
            requestType: GiphyContentRequestType.emoji,
            rating: GiphyRating.g,
          ),
          StudioMode.gif => GiphyContentRequest.trendingGifs(
            rating: GiphyRating.g,
          ),
          StudioMode.sticker => GiphyContentRequest.trendingStickers(
            rating: GiphyRating.g,
          ),
        };

  void _submit() {
    final term = _query.text.trim();
    if (term.isEmpty || term.characters.length > 50 || !widget.active()) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(
      () => _request = GiphyContentRequest(
        mediaType: switch (_mode) {
          StudioMode.text => GiphyMediaType.text,
          StudioMode.gif => GiphyMediaType.gif,
          StudioMode.sticker => GiphyMediaType.sticker,
          StudioMode.emoji => GiphyMediaType.emoji,
        },
        rating: GiphyRating.g,
        requestType: _mode == StudioMode.text
            ? GiphyContentRequestType.animate
            : GiphyContentRequestType.search,
        searchQuery: term,
      ),
    );
  }

  Future<Uint8List?> _load(http.Client client, String url) async {
    try {
      final uri = Uri.parse(url);
      if (uri.scheme != 'https' ||
          uri.userInfo.isNotEmpty ||
          uri.port != 443 ||
          !uri.host.endsWith('.giphy.com') ||
          uri.toString() != url) {
        return null;
      }
      final response = await client.send(
        http.Request('GET', uri)..followRedirects = false,
      );
      const limit = 25 * 1024 * 1024;
      if (response.statusCode != 200 ||
          response.headers['content-type']
                  ?.split(';')
                  .first
                  .trim()
                  .toLowerCase() !=
              'image/gif' ||
          (response.contentLength ?? 0) > limit) {
        return null;
      }
      final data = BytesBuilder(copy: false);
      await for (final part in response.stream) {
        if (data.length + part.length > limit || _client != client) {
          return null;
        }
        data.add(part);
      }
      final bytes = data.takeBytes();
      if (bytes.length < 10 ||
          !['GIF87a', 'GIF89a'].contains(String.fromCharCodes(bytes.take(6)))) {
        return null;
      }
      final header = ByteData.sublistView(bytes);
      if (header.getUint16(6, Endian.little) *
              header.getUint16(8, Endian.little) >
          16000000) {
        return null;
      }
      return bytes;
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  Future<void> _select(GiphyContentRequest request, StudioMedia media) async {
    if (!mounted ||
        _preview ||
        !identical(request, _request) ||
        !widget.active() ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _preview = true;
    final client = _client = widget.studio.client();
    final bytes = _load(client, media.url).timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        client.close();
        return null;
      },
    );
    final result = await showModalBottomSheet<Uint8List>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              giphyAttribution(),
              if (media.creator.isNotEmpty)
                Text(
                  '@${media.creator}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              FutureBuilder<Uint8List?>(
                future: bytes,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Padding(
                      padding: EdgeInsets.all(24),
                      child: CircularProgressIndicator(),
                    );
                  }
                  final data = snapshot.data;
                  if (data == null) {
                    return const Text('This GIF is unavailable.');
                  }
                  return Image(
                    image: TransientGif(data),
                    height: 200,
                    fit: BoxFit.contain,
                    errorBuilder: (_, _, _) =>
                        const Text('This GIF is unavailable.'),
                    frameBuilder: (context, child, frame, _) => Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        child,
                        FilledButton.icon(
                          key: const Key('studio-send'),
                          icon: const Icon(Icons.send_rounded),
                          label: Text(
                            widget.replace
                                ? 'Replace draft and send'
                                : 'Send to chat',
                          ),
                          onPressed: frame == null
                              ? null
                              : () => Navigator.pop(context, data),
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
    client.close();
    _client = null;
    _preview = false;
    if (mounted &&
        result != null &&
        widget.active() &&
        identical(request, _request)) {
      Navigator.pop<StudioResult>(context, (
        bytes: result,
        sticker: _mode != StudioMode.gif,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = _mode == StudioMode.text;
    final request = _request;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.onOtherSources == null ? 'GIPHY Studio' : 'GIFs & stickers',
        ),
        actions: [
          if (widget.onOtherSources != null)
            IconButton(
              tooltip: 'Other media sources',
              icon: const Icon(Icons.tune),
              onPressed: () {
                widget.onOtherSources!(_query.text);
                Navigator.pop(context);
              },
            ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Center(child: giphyAttribution()),
          ),
        ],
      ),
      body: SafeArea(
        child: FutureBuilder<void>(
          future: _ready,
          builder: (context, state) {
            if (state.hasError) {
              return const Center(
                child: Text('GIPHY is unavailable. Try the regular picker.'),
              );
            }
            if (state.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            return Column(
              children: [
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      for (final mode in StudioMode.values)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            showCheckmark: false,
                            selected: mode == _mode,
                            label: Text(switch (mode) {
                              StudioMode.text => 'Animate text',
                              StudioMode.emoji => 'Emoji',
                              StudioMode.gif => 'GIFs',
                              StudioMode.sticker => 'Stickers',
                            }),
                            onSelected: (_) => _modeChanged(mode),
                          ),
                        ),
                    ],
                  ),
                ),
                if (_mode != StudioMode.emoji)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TextField(
                          key: const Key('studio-query'),
                          controller: _query,
                          maxLength: 50,
                          autocorrect: false,
                          enableSuggestions: false,
                          enableIMEPersonalizedLearning: false,
                          decoration: InputDecoration(
                            counterText: '',
                            hintText: text
                                ? 'Text to animate'
                                : 'Search or @creator',
                            border: const OutlineInputBorder(),
                            suffixIcon: text
                                ? null
                                : IconButton(
                                    tooltip: 'Search',
                                    icon: const Icon(Icons.search),
                                    onPressed: _submit,
                                  ),
                          ),
                          onSubmitted: text ? null : (_) => _submit(),
                        ),
                        if (text)
                          Wrap(
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (widget.draft.trim().isNotEmpty &&
                                  widget.draft.characters.length <= 50)
                                TextButton(
                                  onPressed: () {
                                    if (widget.active()) {
                                      _query.text = widget.draft;
                                    }
                                  },
                                  child: const Text('Use draft'),
                                ),
                              FilledButton.tonal(
                                onPressed: _submit,
                                child: const Text('Animate'),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    'Search and animation requests go to GIPHY.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                Expanded(
                  child: request == null
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              text
                                  ? 'Enter text to animate.'
                                  : 'Search GIFs or stickers.',
                              textAlign: TextAlign.center,
                            ),
                          ),
                        )
                      : widget.studio.grid(
                          context,
                          request,
                          (media) => _select(request, media),
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
