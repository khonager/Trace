part of 'chats_page.dart';

class _MediaSearchSheet extends StatefulWidget {
  const _MediaSearchSheet({
    required this.mediaSearch,
    required this.openStudio,
    required this.initialText,
    required this.onLocalFavorites,
    required this.replaceable,
    required this.client,
    required this.room,
    required this.settings,
    required this.cooldowns,
    required this.favoriteStore,
  });
  final VoidCallback onLocalFavorites;
  final String initialText, room;
  final MatrixClientPort client;
  final MediaSearchPort mediaSearch;
  final ValueChanged<String>? openStudio;
  final MediaFavoriteStore favoriteStore;
  final bool Function() replaceable;
  final AppearanceSettings? settings;
  final Map<String, DateTime> cooldowns;
  @override
  State<_MediaSearchSheet> createState() => _MediaSearchSheetState();
}

class _MediaSearchSheetState extends State<_MediaSearchSheet> {
  late final _query = TextEditingController(text: widget.initialText);
  late MediaBoard _board;
  String _source = 'primary';
  String _filter = 'All';
  static const _credential = 'trace.klipy.app.v1';
  KlipySearch _klipy = KlipySearch('');
  final _saved = <MediaSearchKind, List<MediaSearchResult>>{};
  bool _favorites = false;
  bool _currentSheet() =>
      mounted && ModalRoute.of(context)?.isCurrent == true && !_favorites;
  PackFavorites? _packFavorites;
  Future<void> _loadPacks() async {
    final account = widget.client.current.account;
    if (account == null || _packFavorites != null) return;
    final store = _packFavorites = PackFavorites(account.userId);
    try {
      await store.ready;
      if (mounted) setState(() {});
    } catch (_) {
      _notice('Could not load pack favorites.');
    }
  }

  Future<void> _togglePack(MediaSearchResult item) async {
    final store = _packFavorites;
    if (store == null || !_matrix) return;
    try {
      await store.toggle(item);
      if (mounted) setState(() {});
    } catch (_) {
      _notice('Could not save pack favorite.');
    }
  }

  bool get _matrix => _source == 'matrix';
  MatrixPacks? get _packs =>
      widget.client is MatrixPacks ? widget.client as MatrixPacks : null;
  bool get _giphy =>
      widget.mediaSearch is ConfiguredMediaSearchClient &&
      (widget.mediaSearch as ConfiguredMediaSearchClient).usesGiphy;
  String get _provider => _matrix
      ? 'Matrix packs'
      : _source == 'klipy'
      ? 'KLIPY'
      : _giphy
      ? 'GIPHY'
      : 'Web';
  bool get _canSave => _source == 'primary' && !_giphy;
  MediaBoard _newBoard() => MediaBoard(
    _source == 'klipy' ? _klipy : widget.mediaSearch,
    widget.cooldowns,
    _source,
  );
  @override
  void initState() {
    super.initState();
    final saved = widget.settings?.mediaProvider;
    if (saved == 'klipy' || saved == 'matrix') _source = saved!;
    _board = _newBoard();
    if (_matrix) unawaited(_loadPacks());
    if (_source == 'klipy') unawaited(_readKey(restoring: true));
    if (_source == 'primary' &&
        _giphy &&
        _query.text.trim().isNotEmpty &&
        _query.text.trim().characters.length <= 50) {
      _board.commit(_query.text, MediaSearchKind.values, active: _currentSheet);
    }
    _restore();
  }

  Future<void> _restore() async {
    for (final k in MediaSearchKind.values) {
      try {
        final items = await widget.favoriteStore.load(k);
        if (mounted) setState(() => _saved.putIfAbsent(k, () => items));
      } catch (_) {}
    }
  }

  Future<void> _readKey({bool restoring = false}) async {
    final board = _board;
    var value = '';
    try {
      value = await traceSecureStorage.read(key: _credential) ?? '';
    } catch (_) {
      // A locked store must not strand the picker on an unusable source.
    }
    if (!mounted || board != _board) return;
    if (KlipySearch(value).isConfigured) {
      _useKey(value);
    } else if (restoring) {
      // Manual fallback only. Do not re-enable background recommendations.
      _choose('primary', persist: false);
    }
  }

  void _useKey(String value) {
    setState(() {
      _board.dispose();
      _klipy = KlipySearch(value);
      _board = _newBoard();
    });
  }

  void _choose(String? value, {bool persist = true}) {
    if (value == null || value == _source) return;
    setState(() {
      _board.dispose();
      _source = value;
      _favorites = false;
      _filter = 'All';
      _board = _newBoard();
    });
    if (persist) widget.settings?.selectMediaProvider(value);
    if (_matrix) unawaited(_loadPacks());
    if (value == 'klipy') unawaited(_readKey());
  }

  Future<void> _keyDialog() async {
    var value = '';
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('KLIPY app key'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Use a non-ad integration key. Stored in secure storage on this device. Searches and shares go directly to KLIPY.',
            ),
            TextField(
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              onChanged: (v) => value = v.trim(),
              decoration: const InputDecoration(labelText: 'App key'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          if (_klipy.isConfigured)
            TextButton(
              onPressed: () => Navigator.pop(context, ''),
              child: const Text('Remove'),
            ),
          FilledButton(
            onPressed: () {
              if (KlipySearch(value).isConfigured) {
                Navigator.pop(context, value);
              } else {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Enter a valid app key.')),
                );
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (!mounted || result == null) return;
    try {
      if (result.isEmpty) {
        await traceSecureStorage.delete(key: _credential);
      } else {
        await traceSecureStorage.write(key: _credential, value: result);
      }
      if (!mounted) return;
      _useKey(result);
      if (result.isEmpty) _choose('primary', persist: false);
    } catch (_) {
      _notice('Secure storage is unavailable. Key not changed.');
    }
  }

  void _notice(String message) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  void dispose() {
    _board.dispose();
    _query.dispose();
    super.dispose();
  }

  Iterable<MediaSearchKind> get _kinds => MediaSearchKind.values.where(
    (k) =>
        _filter == 'All' ||
        _filter == (k == MediaSearchKind.gif ? 'GIFs' : 'Stickers'),
  );
  void _search([MediaSearchKind? only]) {
    if (_sending) return;
    FocusScope.of(context).unfocus();
    setState(() => _favorites = false);
    if (!_matrix && _board.provider.isConfigured) {
      _board.commit(
        _query.text,
        only == null ? _kinds.toList() : [only],
        active: _currentSheet,
      );
    }
  }

  Future<void> _favorite(MediaSearchKind kind, MediaSearchResult item) async {
    final next = [...?_saved[kind]];
    final inList = next.any((e) => mediaFavoriteId(e) == mediaFavoriteId(item));
    if (inList) {
      next.removeWhere((e) => mediaFavoriteId(e) == mediaFavoriteId(item));
    } else {
      next.insert(0, item);
    }
    setState(
      () => _saved[kind] = next.take(mediaFavoriteLimitPerKind).toList(),
    );
    await widget.favoriteStore.save(kind, _saved[kind]!).catchError((_) {});
  }

  Future<void> _import() async {
    final file = await pickChatAttachment(type: FileType.image);
    if (file == null || !mounted) return;
    try {
      final bytes = await file.readAsBytes();
      if (bytes.length > 5242880 || bytes.length < 12) {
        throw const FormatException();
      }
      final mime = switch (bytes.take(4).toList()) {
        [137, 80, 78, 71] => 'image/png',
        [71, 73, 70, 56] => 'image/gif',
        [82, 73, 70, 70]
            when String.fromCharCodes(bytes.sublist(8, 12)) == 'WEBP' =>
          'image/webp',
        _ => throw const FormatException(),
      };
      final codec = await ui.instantiateImageCodec(bytes, targetWidth: 160);
      codec.dispose();
      if (!mounted) return;
      var name = '';
      final confirmed = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: const Text('Add a room sticker?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Image(image: TransientGif(bytes), height: 96),
              const Text(
                'Only add images you can share. This creates a new room pack. The file and name are visible to room members and homeservers, even in encrypted rooms.',
              ),
              TextField(
                maxLength: 48,
                onChanged: (v) => name = v,
                decoration: const InputDecoration(
                  labelText: 'Sticker name',
                  helperText: 'Letters, digits, _ or -',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, name),
              child: const Text('Publish to room'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed == null) return;
      if (!RegExp(r'^[A-Za-z0-9_-]{1,48}$').hasMatch(confirmed)) {
        _notice('Use letters, digits, _ or - for the sticker name.');
        return;
      }
      await _packs!.publishSticker(widget.room, confirmed, mime, bytes);
      _notice('Sticker published. It appears when Matrix syncs.');
      if (mounted) setState(() {});
    } catch (_) {
      _notice(
        'Could not add sticker. Check room permissions and use PNG, GIF or WebP up to 5 MB.',
      );
    }
  }

  Future<DownloadedMedia> _download(MediaSearchResult r) async {
    if (r.pack == null) return _board.provider.download(r);
    final bytes = await widget.client.downloadMedia(r.downloadUri);
    if (bytes.length > 25 * 1024 * 1024) throw const FormatException();
    return DownloadedMedia(bytes: bytes, mimeType: r.mimeType);
  }

  bool get _direct => _source == 'primary' && _giphy;
  bool _sending = false;
  int _revision = 0;
  Future<void> _sendDirect(
    MediaSearchResult result,
    MediaSearchKind kind,
  ) async {
    if (!mounted || _sending || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final board = _board;
    final revision = _revision;
    final replace = widget.replaceable();
    _sending = true;
    result.event?.call('onclick');
    try {
      final media = await _download(result);
      if (!mounted ||
          board != _board ||
          revision != _revision ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      Navigator.pop<_MediaPick>(context, (
        kind: kind,
        result: result,
        media: media,
        replace: replace,
      ));
    } catch (_) {
      if (mounted) _notice('Could not load media. Try another result.');
    } finally {
      _sending = false;
    }
  }

  Future<void> _preview(MediaSearchResult result, MediaSearchKind kind) async {
    FocusScope.of(context).unfocus();
    final replace = widget.replaceable();
    result.event?.call('onclick');
    final download = _download(result);
    final media = await showDialog<DownloadedMedia>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(
          kind == MediaSearchKind.gif ? 'Preview GIF' : 'Preview sticker',
        ),
        content: FutureBuilder<DownloadedMedia>(
          future: download,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            final data = snapshot.data;
            if (data == null) {
              return const Text(
                'Could not load this media. Try another result.',
              );
            }
            final video = data.mimeType.startsWith('video/');
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (result.source.toUpperCase() == 'GIPHY') giphyAttribution(),
                Text(
                  result.source,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (video) const Text('Video · still preview'),
                Image(
                  image: video
                      ? NetworkImage(result.previewUri.toString())
                      : TransientGif(data.bytes),
                  height: 170,
                  fit: BoxFit.contain,
                  semanticLabel: result.title,
                  errorBuilder: (_, _, _) =>
                      const Text('Preview unavailable. Try another result.'),
                  frameBuilder: (context, child, frame, _) => Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      child,
                      const SizedBox(height: 12),
                      if (replace)
                        const Text(
                          'Your draft clears only after a successful send.',
                          textAlign: TextAlign.center,
                        ),
                      FilledButton.icon(
                        key: const Key('send-reviewed-media'),
                        onPressed: frame == null
                            ? null
                            : () => Navigator.pop(context, data),
                        icon: const Icon(Icons.send_rounded),
                        label: Text(
                          replace ? 'Replace draft and send' : 'Send to chat',
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (mounted && media != null && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop<_MediaPick>(context, (
        kind: kind,
        result: result,
        media: media,
        replace: replace,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    return FractionallySizedBox(
      heightFactor: 0.9,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: DropdownButton<String>(
                      key: const Key('media-provider'),
                      value: _source,
                      isExpanded: true,
                      items: [
                        DropdownMenuItem(
                          value: 'primary',
                          child: Text(
                            _giphy || widget.openStudio != null
                                ? 'GIPHY'
                                : 'Web search',
                          ),
                        ),
                        const DropdownMenuItem(
                          value: 'klipy',
                          child: Text('KLIPY'),
                        ),
                        const DropdownMenuItem(
                          value: 'matrix',
                          child: Text('Matrix packs'),
                        ),
                      ],
                      onChanged: _choose,
                    ),
                  ),
                  if (_provider == 'GIPHY') giphyAttribution(),
                  if (_direct ||
                      widget.openStudio != null && _source == 'primary')
                    IconButton(
                      tooltip: 'Local favorites',
                      onPressed: () {
                        if (_sending) return;
                        widget.onLocalFavorites();
                        Navigator.pop(context);
                      },
                      icon: const Icon(Icons.star_outline),
                    ),
                  if (_source == 'klipy')
                    IconButton(
                      onPressed: _keyDialog,
                      tooltip: 'KLIPY app key',
                      icon: const Icon(Icons.key),
                    ),
                  if (_matrix && _packFavorites != null)
                    IconButton(
                      tooltip: 'Pack favorites',
                      onPressed: () => setState(() => _favorites = !_favorites),
                      icon: Icon(_favorites ? Icons.star : Icons.star_outline),
                    ),
                  if (_matrix && _packs?.canPublishPack(widget.room) == true)
                    IconButton(
                      onPressed: _import,
                      tooltip: 'Add room sticker',
                      icon: const Icon(Icons.add_photo_alternate_outlined),
                    ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              TextField(
                key: const Key('media-search-gif'),
                controller: _query,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                autofocus: _query.text.isEmpty,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _search(),
                onChanged: (text) {
                  _revision++;
                  _board.edit(text);
                  setState(() => _favorites = false);
                  if (!_matrix &&
                      _source == 'primary' &&
                      _board.provider.isConfigured &&
                      widget.openStudio == null) {
                    _board.commit(
                      text,
                      _kinds,
                      active: _currentSheet,
                      delay: const Duration(milliseconds: 480),
                    );
                  }
                },
                decoration: InputDecoration(
                  hintText: _matrix ? 'Find a sticker' : 'Search $_provider',
                  prefixIcon: const Icon(Icons.gif_box_outlined),
                  suffixIcon: IconButton(
                    key: const Key('media-search-submit'),
                    tooltip: 'Search',
                    onPressed: () => _search(),
                    icon: const Icon(Icons.search),
                  ),
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _matrix
                    ? 'Matrix packs · Tap to send · Hold to favorite'
                    : _direct
                    ? 'GIPHY · Tap a result to send'
                    : 'Searches go to $_provider outside chat encryption.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (!_matrix)
                Row(
                  children: [
                    Expanded(
                      child: SegmentedButton<String>(
                        showSelectedIcon: false,
                        segments: const [
                          ButtonSegment(value: 'All', label: Text('All')),
                          ButtonSegment(value: 'GIFs', label: Text('GIFs')),
                          ButtonSegment(
                            value: 'Stickers',
                            label: Text('Stickers'),
                          ),
                        ],
                        selected: {_filter},
                        onSelectionChanged: (v) =>
                            setState(() => _filter = v.single),
                      ),
                    ),
                    if (_canSave)
                      IconButton(
                        key: const Key('media-favorites-gif'),
                        tooltip:
                            'Favorites (${_saved.values.fold<int>(0, (n, l) => n + l.length)})',
                        onPressed: () =>
                            setState(() => _favorites = !_favorites),
                        icon: Icon(
                          _favorites ? Icons.star : Icons.star_outline,
                        ),
                      ),
                  ],
                ),
              Expanded(
                child: ListenableBuilder(
                  listenable: _board,
                  builder: (context, _) => _body(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body() {
    if (_matrix) {
      final q = _query.text.trim().toLowerCase();
      final matches = (_packs?.stickers(widget.room) ?? [])
          .where((e) => !_favorites || _packFavorites?.contains(e) == true)
          .where(
            (e) => '${e.id} ${e.title} ${e.source}'.toLowerCase().contains(q),
          )
          .toList();
      if (matches.isEmpty && _favorites) {
        return const Center(child: Text('No matching pack favorites'));
      }
      if (matches.isEmpty) {
        return const Center(
          child: Text(
            'No matching stickers. Try clearing the search or adding a room pack.',
          ),
        );
      }
      return GridView.builder(
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 150,
        ),
        itemCount: matches.length,
        itemBuilder: (_, i) => _tile(matches[i], MediaSearchKind.sticker),
      );
    }
    final studio = widget.openStudio;
    if (_source == 'primary' && studio != null) {
      return _MediaSearchMessage(
        icon: Icons.gif_box_outlined,
        title: 'GIPHY Studio',
        body: 'Choose GIFs or stickers in Studio. Edit your search there.',
        action: TextButton(
          onPressed: () {
            studio(_query.text);
            Navigator.pop(context);
          },
          child: const Text('Search GIPHY'),
        ),
      );
    }
    if (!_board.provider.isConfigured && !_favorites) {
      return _MediaSearchMessage(
        icon: Icons.settings_outlined,
        title: _source == 'klipy'
            ? 'Connect KLIPY'
            : 'Media search is not configured',
        body: _source == 'klipy'
            ? 'Use your KLIPY app key for GIFs and stickers.'
            : 'GIPHY search is unavailable in this build. Try Matrix packs.',
        action: _source == 'klipy'
            ? TextButton(onPressed: _keyDialog, child: const Text('Add key'))
            : null,
      );
    }
    if (_direct) {
      return CustomScrollView(
        slivers: [
          for (final kind in _kinds) SliverToBoxAdapter(child: _section(kind)),
          _combinedGrid(),
        ],
      );
    }
    return ListView(
      children: [
        if (_source == 'klipy') const Text('Powered by KLIPY'),
        if (!_favorites &&
            _board.sections.values.every(
              (s) => s.displayed == null && s.failure == null && !s.busy,
            ))
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: Text(
              'Edit your search here. Your chat draft stays unchanged.',
              textAlign: TextAlign.center,
            ),
          ),
        for (final k in _kinds) _section(k),
      ],
    );
  }

  Widget _combinedGrid() {
    final entries = <({MediaSearchKind kind, MediaSearchResult item})>[];
    final lists = {
      for (final kind in _kinds) kind: _board.sections[kind]!.results,
    };
    for (var i = 0; lists.values.any((items) => i < items.length); i++) {
      for (final entry in lists.entries) {
        if (i < entry.value.length) {
          entries.add((kind: entry.key, item: entry.value[i]));
        }
      }
    }
    return SliverGrid.builder(
      key: const Key('media-all-grid'),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 180,
        mainAxisSpacing: 6,
        crossAxisSpacing: 6,
      ),
      itemCount: entries.length,
      itemBuilder: (_, index) =>
          _tile(entries[index].item, entries[index].kind),
    );
  }

  Widget _section(MediaSearchKind k) {
    final section = _board.sections[k]!;
    final items = _favorites
        ? _saved[k] ?? <MediaSearchResult>[]
        : section.results;
    final sticker = k == MediaSearchKind.sticker;
    final previous =
        !_favorites &&
        section.displayed != null &&
        section.displayed != _query.text.trim();
    if (!_favorites &&
        section.displayed == null &&
        !section.busy &&
        section.failure == null) {
      return const SizedBox.shrink();
    }
    if (_direct &&
        !previous &&
        !section.busy &&
        section.failure == null &&
        items.isNotEmpty) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 4),
          child: Text(
            '${sticker ? "Stickers" : "GIFs"}${previous ? " · previous search" : ""}',
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
        if (!_favorites && section.busy) const LinearProgressIndicator(),
        if (!_favorites && section.failure != null)
          Row(
            children: [
              Expanded(child: Text(section.failure!)),
              TextButton(
                key: Key('retry-${k.name}'),
                onPressed:
                    _board.seconds > 0 ||
                        section.requested != _query.text.trim()
                    ? null
                    : () => _search(k),
                child: Text(
                  _board.seconds > 0 ? 'Retry in ${_board.seconds}s' : 'Retry',
                ),
              ),
            ],
          ),
        if (items.isEmpty && (_favorites || section.displayed != null))
          Text(_favorites ? 'No favorites yet' : 'No matches'),
        if (!_direct && items.isNotEmpty)
          SizedBox(
            height: sticker ? 112 : 136,
            child: GridView.builder(
              key: Key('results-${k.name}'),
              scrollDirection: Axis.horizontal,
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: sticker ? 148 : 220,
                mainAxisSpacing: 8,
              ),
              itemCount: items.length,
              itemBuilder: (_, i) => _tile(items[i], k),
            ),
          ),
      ],
    );
  }

  Widget _tile(MediaSearchResult result, MediaSearchKind kind) {
    final stickers = kind == MediaSearchKind.sticker;
    final isFavorite =
        _saved[kind]?.any(
          (e) => mediaFavoriteId(e) == mediaFavoriteId(result),
        ) ??
        false;
    return Semantics(
      button: true,
      label: '${result.title}, from ${result.source}',
      child: InkWell(
        key: Key('media-search-result-${result.id}'),
        onTap: () => _source == 'klipy'
            ? _preview(result, kind)
            : _sendDirect(result, kind),
        onLongPress: _matrix
            ? () => unawaited(_togglePack(result))
            : () => _notice(
                'Favorites are available for local and Matrix stickers.',
              ),
        borderRadius: BorderRadius.circular(12),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(
                color: Theme.of(context).colorScheme.surfaceContainerHigh,
                child: Padding(
                  padding: EdgeInsets.all(stickers ? 12 : 0),
                  child: _matrix || result.event != null
                      ? _LiveTile(
                          key: ObjectKey(result),
                          result: result,
                          client: widget.client,
                          sticker: stickers,
                        )
                      : Image.network(
                          result.previewUri.toString(),
                          fit: stickers ? BoxFit.contain : BoxFit.cover,
                          errorBuilder: (_, _, _) =>
                              const Icon(Icons.broken_image_outlined, size: 36),
                        ),
                ),
              ),
              if (_matrix && _packFavorites?.contains(result) == true)
                const Positioned(
                  top: 4,
                  left: 4,
                  child: Icon(Icons.star, color: Colors.amber),
                ),
              if (_matrix && result.pack!.room.isNotEmpty)
                Positioned(
                  top: 0,
                  right: 0,
                  child: IconButton.filledTonal(
                    tooltip: 'Use pack in all rooms',
                    onPressed: () async {
                      final pack = result.pack!;
                      try {
                        await _packs!.enablePack(pack.room, pack.key);
                        _notice('Pack enabled in all rooms.');
                      } catch (_) {
                        _notice('Could not enable pack.');
                      }
                    },
                    icon: const Icon(Icons.star_outline),
                  ),
                ),
              if (_canSave)
                Positioned(
                  top: 2,
                  right: 2,
                  child: IconButton.filledTonal(
                    key: Key('media-favorite-${result.id}'),
                    tooltip: isFavorite
                        ? 'Remove from favorites'
                        : 'Add to favorites',
                    onPressed: () => unawaited(_favorite(kind, result)),
                    icon: Icon(isFavorite ? Icons.star : Icons.star_outline),
                  ),
                ),
              Positioned(
                left: 6,
                bottom: 6,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    child: Text(
                      result.source,
                      style: const TextStyle(color: Colors.white, fontSize: 11),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LiveTile extends StatefulWidget {
  const _LiveTile({
    super.key,
    required this.result,
    required this.client,
    required this.sticker,
  });
  final MediaSearchResult result;
  final MatrixClientPort client;
  final bool sticker;
  @override
  State<_LiveTile> createState() => _LiveTileState();
}

class _LiveTileState extends State<_LiveTile> {
  final _http = http.Client();
  bool _loaded = false;
  late final Future<Uint8List> _bytes = _load();
  Future<Uint8List> _load() async {
    final r = widget.result;
    if (r.pack != null) {
      return widget.client
          .downloadMediaThumbnail(r.previewUri, width: 160, height: 160)
          .catchError((_) => widget.client.downloadMedia(r.previewUri));
    }
    final response = await _http
        .get(r.previewUri)
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) throw const FormatException();
    return response.bodyBytes;
  }

  @override
  void dispose() {
    _http.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
    future: _bytes,
    builder: (context, snapshot) {
      if (snapshot.hasError) return const Icon(Icons.broken_image_outlined);
      if (!snapshot.hasData) return const SizedBox.shrink();
      return Image(
        image: TransientGif(snapshot.requireData),
        fit: widget.sticker ? BoxFit.contain : BoxFit.cover,
        errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
        frameBuilder: (context, child, frame, _) {
          if (frame != null && !_loaded) {
            _loaded = true;
            widget.result.event?.call('onload');
          }
          return child;
        },
      );
    },
  );
}
