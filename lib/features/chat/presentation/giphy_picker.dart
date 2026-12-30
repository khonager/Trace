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

enum StudioMode { all, gif, sticker, text, emoji }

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
  VoidCallback? onLocalFavorites,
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
        onLocalFavorites: onLocalFavorites,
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
    this.onLocalFavorites,
  });
  final GiphyStudio studio;
  final String draft;
  final bool replace;
  final bool Function() active;
  final StudioMode initialMode;
  final VoidCallback? onLocalFavorites;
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
  bool _sending = false;
  GiphyContentRequest? _stickers;
  Timer? _hold;
  bool _held = false;
  Timer? _pause;
  String? _submitted;
  void _edit(String value) {
    _pause?.cancel();
    if (_sending) {
      _client?.close();
      _client = null;
      _sending = false;
    }
    if (!widget.active()) return;
    if (_mode == StudioMode.text) {
      if (_request != null) setState(() => _request = null);
      return;
    }
    if (_mode == StudioMode.emoji) return;
    if (value.trim().isEmpty) {
      _submit();
    } else {
      _pause = Timer(const Duration(milliseconds: 480), _submit);
    }
  }

  void _commitAll(String term) {
    _submitted = term;
    GiphyContentRequest query(GiphyMediaType type) => GiphyContentRequest(
      mediaType: type,
      rating: GiphyRating.g,
      requestType: GiphyContentRequestType.search,
      searchQuery: term,
    );
    _request = term.isEmpty
        ? GiphyContentRequest.trendingGifs(rating: GiphyRating.g)
        : query(GiphyMediaType.gif);
    _stickers = term.isEmpty
        ? GiphyContentRequest.trendingStickers(rating: GiphyRating.g)
        : query(GiphyMediaType.sticker);
  }

  @override
  void initState() {
    super.initState();
    if (_mode == StudioMode.all &&
        widget.draft.trim().characters.length <= 50) {
      _commitAll(_query.text.trim());
    } else {
      _request = _initialRequest(_mode);
    }
  }

  @override
  void dispose() {
    _pause?.cancel();
    _hold?.cancel();
    _client?.close();
    _query.dispose();
    super.dispose();
  }

  void _modeChanged(StudioMode mode) {
    if (_sending || mode == _mode || !widget.active()) {
      return;
    }
    final editing = _pause?.isActive == true;
    _pause?.cancel();
    FocusScope.of(context).unfocus();
    setState(() {
      _mode = mode;
      if (_submitted != null &&
          _query.text.trim() == _submitted &&
          (mode == StudioMode.all ||
              mode == StudioMode.gif ||
              mode == StudioMode.sticker)) {
        if (_stickers == null) _commitAll(_submitted!);
      } else {
        _stickers = null;
        _request = _initialRequest(mode);
        if (mode == StudioMode.all && _query.text.trim().isEmpty) {
          _commitAll('');
        }
      }
    });
    if (editing) _edit(_query.text);
  }

  GiphyContentRequest? _initialRequest(StudioMode mode) =>
      mode != StudioMode.emoji && _query.text.trim().isNotEmpty
      ? null
      : switch (mode) {
          StudioMode.all || StudioMode.text => null,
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
    _pause?.cancel();
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    final term = _query.text.trim();
    if (_sending ||
        (_mode == StudioMode.text && term.isEmpty) ||
        term.characters.length > 50 ||
        !widget.active()) {
      return;
    }
    if (_mode == StudioMode.text) FocusScope.of(context).unfocus();
    if (_mode == StudioMode.all ||
        widget.initialMode == StudioMode.all &&
            (_mode == StudioMode.gif || _mode == StudioMode.sticker)) {
      if (_submitted != term || _stickers == null) {
        setState(() => _commitAll(term));
      }
      return;
    }
    if (term.isEmpty) {
      setState(() => _request = _initialRequest(_mode));
      return;
    }
    if (_request?.searchQuery == term) return;
    if (_mode != StudioMode.text) _submitted = term;
    setState(
      () => _request = GiphyContentRequest(
        mediaType: switch (_mode) {
          StudioMode.text => GiphyMediaType.text,
          StudioMode.all || StudioMode.gif => GiphyMediaType.gif,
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
        _sending ||
        (!identical(request, _request) && !identical(request, _stickers)) ||
        !widget.active() ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (_held || _pause?.isActive == true) return;
    _sending = true;
    final client = _client = widget.studio.client();
    final bytes = _load(client, media.url).timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        client.close();
        return null;
      },
    );
    final result = await bytes;
    if (!identical(client, _client)) return;
    _client = null;
    if (!mounted ||
        !widget.active() ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (result == null) {
      _sending = false;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not load media. Try another result.'),
        ),
      );
      return;
    }
    Navigator.pop<StudioResult>(context, (
      bytes: result,
      sticker: request.mediaType != GiphyMediaType.gif,
    ));
  }

  Widget _grid(GiphyContentRequest request) => Listener(
    onPointerDown: (_) {
      _hold?.cancel();
      _held = false;
      _hold = Timer(const Duration(milliseconds: 500), () {
        _held = true;
      });
    },
    onPointerCancel: (_) => _hold?.cancel(),
    onPointerUp: (_) => _hold?.cancel(),
    child: widget.studio.grid(
      context,
      request,
      (media) => _select(request, media),
    ),
  );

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
                      if (widget.onLocalFavorites != null)
                        IconButton(
                          tooltip: 'Local favorites',
                          icon: const Icon(Icons.star_outline),
                          onPressed: () {
                            if (_sending) return;
                            widget.onLocalFavorites!();
                            Navigator.pop(context);
                          },
                        ),
                      for (final mode in StudioMode.values.where(
                        (m) =>
                            m != StudioMode.all ||
                            widget.initialMode == StudioMode.all,
                      ))
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            showCheckmark: false,
                            selected: mode == _mode,
                            label: Text(switch (mode) {
                              StudioMode.all => 'All',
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
                          onChanged: _edit,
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
                                      _edit(_query.text);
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
                    'GIPHY · Tap a result to send',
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
                      : _mode == StudioMode.all && _stickers != null
                      ? Row(
                          children: [
                            Expanded(child: _grid(request)),
                            Expanded(child: _grid(_stickers!)),
                          ],
                        )
                      : _grid(
                          _mode == StudioMode.sticker && _stickers != null
                              ? _stickers!
                              : request,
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
