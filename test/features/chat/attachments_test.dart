import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel, LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:trace/core/matrix/matrix_client_port.dart';
import 'package:trace/features/chat/application/attachment_picker.dart';
import 'package:trace/features/chat/application/composer_actions.dart';
import 'package:trace/features/chat/application/media_favorites.dart';
import 'package:trace/features/chat/application/media_search.dart';
import 'package:trace/features/settings/application/appearance_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace/features/chat/presentation/chats_page.dart';

void main() {
  testWidgets('Ctrl+V stages an image and removing it never sends it', (
    tester,
  ) async {
    final client = _AttachmentClient();
    const channel = MethodChannel('pasteboard');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'files') return <String>[];
      if (call.method == 'image') return Uint8List.fromList([137, 80, 78, 71]);
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await _openChat(tester, client: client, picker: () async => null);
    await tester.tap(find.byKey(const Key('message-composer-room-1')));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(client.sentName, isNull);
    final chip = tester.widget<InputChip>(find.byType(InputChip));
    chip.onDeleted!();
    await tester.pump();
    expect(find.byType(InputChip), findsNothing);
    expect(client.sentName, isNull);
  });

  testWidgets('shows an actionable error when the system picker fails', (
    tester,
  ) async {
    await _openChat(
      tester,
      client: _AttachmentClient(),
      picker: () async => throw Exception('FileChooser is unavailable'),
    );

    await _chooseComposerAction(tester, 'Attach file');
    await tester.pumpAndSettle();

    expect(
      find.text('File picker could not open: FileChooser is unavailable'),
      findsOneWidget,
    );
  });

  testWidgets('reads and sends the selected attachment', (tester) async {
    final client = _AttachmentClient();
    await _openChat(
      tester,
      client: client,
      picker: () async => ChatAttachment(
        name: 'notes.txt',
        readAsBytes: () async => Uint8List.fromList('hello'.codeUnits),
      ),
    );

    await _chooseComposerAction(tester, 'Attach file');
    await tester.pumpAndSettle();

    expect(client.sentName, 'notes.txt');
    expect(client.sentMimeType, 'text/plain');
    expect(client.sentBytes, Uint8List.fromList('hello'.codeUnits));
    expect(find.text('notes.txt sent.'), findsOneWidget);
  });

  testWidgets('opens the photo picker and sends an image', (tester) async {
    final client = _AttachmentClient();
    var photoPickerOpens = 0;
    await _openChat(
      tester,
      client: client,
      picker: () async => null,
      photoPicker: () async {
        photoPickerOpens++;
        return ChatAttachment(
          name: 'holiday.heic',
          readAsBytes: () async => Uint8List.fromList([1, 2, 3]),
        );
      },
    );

    await _chooseComposerAction(tester, 'Attach photo');

    expect(photoPickerOpens, 1);
    expect(client.sentName, 'holiday.heic');
    expect(client.sentMimeType, 'image/heic');
    expect(client.sentBytes, Uint8List.fromList([1, 2, 3]));
  });

  testWidgets('long pressing an action pins it above the input field', (
    tester,
  ) async {
    final pinStore = _MemoryPinStore();
    await _openChat(
      tester,
      client: _AttachmentClient(),
      picker: () async => null,
      pinStore: pinStore,
    );

    await tester.tap(find.byTooltip('Add'));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('Search GIFs'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('pinned-composer-actions')), findsOneWidget);
    expect(
      find.byKey(const Key('pinned-composer-action-gifSearch')),
      findsOneWidget,
    );
    expect(pinStore.actions, [ComposerAction.gifSearch]);
  });

  testWidgets('phone drafts use no media quota and manual search still works', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final settings = AppearanceSettings();
    addTearDown(settings.dispose);
    final media = _FakeMediaSearch();
    final client = _AttachmentClient();
    await _openChat(
      tester,
      client: client,
      picker: () async => null,
      mediaSearch: media,
      settings: settings,
    );
    final field = find.byKey(const Key('message-composer-room-1'));
    final strip = find.byKey(const Key('media-ideas'));
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    for (final enabled in [false, true, false, true]) {
      settings.setMediaSuggestions(enabled);
      await tester.pumpAndSettle();
      for (var i = 0; i < 40; i++) {
        await tester.enterText(field, 'private $i danke');
        await tester.pump();
        expect(strip, enabled ? findsOneWidget : findsNothing);
        expect(media.searches, 0);
        expect(media.downloads, 0);
      }
    }
    expect(
      find
          .byType(Image)
          .evaluate()
          .map((e) => (e.widget as Image).image)
          .whereType<NetworkImage>(),
      isEmpty,
    );
    final stale = tester
        .widget<ActionChip>(find.widgetWithText(ActionChip, 'GIF · thanks'))
        .onPressed!;
    await tester.enterText(field, 'unrelated');
    await tester.pump();
    stale();
    await tester.pumpAndSettle();
    expect(strip, findsNothing);
    expect(find.byKey(const Key('media-search-gif')), findsNothing);
    await tester.enterText(field, 'private Geburtstag 🎂');
    await tester.pump();
    await tester.tap(find.text('GIF · birthday'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('media-search-gif')))
          .controller!
          .text,
      'birthday',
    );
    expect(media.searches, 0);
    expect(media.downloads, 0);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(field).controller!.text,
      'private Geburtstag 🎂',
    );
    await _chooseComposerAction(tester, 'Search GIFs');
    await tester.enterText(find.byKey(const Key('media-search-gif')), 'waves');
    await tester.tap(find.byKey(const Key('media-search-submit')));
    await tester.pumpAndSettle();
    expect(media.searches, 1);
    expect(media.query, 'waves');
    expect(media.downloads, 0);
    expect(client.sentName, isNull);
    await tester.tap(find.byKey(const Key('media-search-result-wave')));
    await tester.pumpAndSettle();
    expect(media.downloads, 1);
    expect(client.sentName, 'A-wave.gif');
    await tester.enterText(field, 'hallo');
    await tester.pump();
    expect(find.text('A wave'), findsOneWidget);
    expect(
      find.descendant(of: strip, matching: find.byType(Image)),
      findsOneWidget,
    );
    settings.setMediaSuggestions(false);
    await tester.pumpAndSettle();
    expect(strip, findsNothing);
    settings.setMediaSuggestions(true);
    await tester.pumpAndSettle();
    expect(find.text('A wave'), findsNothing);
    expect(media.searches, 1);
    expect(media.downloads, 1);
    await tester.enterText(field, '');
    await tester.pumpAndSettle();
    expect(strip, findsNothing);
  });

  testWidgets('saved sticker opens a preview only on tap', (tester) async {
    final settings = AppearanceSettings()..mediaSuggestions = true;
    addTearDown(settings.dispose);
    final media = _FakeMediaSearch();
    final client = _AttachmentClient();
    final store = _MemoryFavoriteStore()
      ..favorites = [
        MediaSearchResult(
          id: 'cat',
          title: 'Sleepy kitten',
          previewUri: Uri.parse('https://example.org/cat.gif'),
          downloadUri: Uri.parse('https://example.org/cat.gif'),
          mimeType: 'image/gif',
          source: 'Brave',
        ),
      ];
    await _openChat(
      tester,
      client: client,
      picker: () async => null,
      mediaSearch: media,
      favoriteStore: store,
      settings: settings,
    );
    await tester.enterText(
      find.byKey(const Key('message-composer-room-1')),
      'Katze',
    );
    await tester.pumpAndSettle();
    final strip = find.byKey(const Key('media-ideas'));
    expect(
      find.descendant(of: strip, matching: find.byType(Image)),
      findsNothing,
    );
    final preview = find.byTooltip('Preview Sticker · Sleepy kitten');
    await tester.ensureVisible(preview);
    await tester.pumpAndSettle();
    await tester.tap(preview);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('media-search-result-cat')), findsOneWidget);
    expect(media.searches, 0);
    expect(media.downloads, 0);
    expect(client.sentName, isNull);
    await tester.tap(find.byKey(const Key('media-search-result-cat')));
    await tester.pumpAndSettle();
    expect(client.sentName, 'sticker-Sleepy-kitten.gif');
    expect(media.downloads, 1);
  });

  testWidgets('searches for and sends a GIF through the media port', (
    tester,
  ) async {
    final client = _AttachmentClient();
    final mediaSearch = _FakeMediaSearch();
    await _openChat(
      tester,
      client: client,
      picker: () async => null,
      mediaSearch: mediaSearch,
    );

    await _chooseComposerAction(tester, 'Search GIFs');
    expect(find.text('Open web search'), findsNothing);
    await tester.enterText(find.byKey(const Key('media-search-gif')), 'waves');
    await tester.tap(find.byKey(const Key('media-search-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('media-search-result-wave')));
    await tester.pumpAndSettle();

    expect(mediaSearch.query, 'waves');
    expect(mediaSearch.safety, MediaSearchSafety.open);
    expect(client.sentName, 'A-wave.gif');
    expect(client.sentMimeType, 'image/gif');
    expect(client.sentBytes, Uint8List.fromList([71, 73, 70]));
  });

  testWidgets('favorites a GIF and shows it in the favorites view', (
    tester,
  ) async {
    final favoriteStore = _MemoryFavoriteStore();
    await _openChat(
      tester,
      client: _AttachmentClient(),
      picker: () async => null,
      mediaSearch: _FakeMediaSearch(),
      favoriteStore: favoriteStore,
    );

    await _chooseComposerAction(tester, 'Search GIFs');
    await tester.enterText(find.byKey(const Key('media-search-gif')), 'waves');
    await tester.tap(find.byKey(const Key('media-search-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('media-favorite-wave')));
    await tester.pump();

    expect(find.text('Favorites (1)'), findsOneWidget);
    expect(favoriteStore.savedKind, MediaSearchKind.gif);
    expect(favoriteStore.favorites.single.id, 'wave');

    await tester.tap(find.byKey(const Key('media-favorites-gif')));
    await tester.pump();
    expect(find.byKey(const Key('media-search-result-wave')), findsOneWidget);
    expect(find.byTooltip('Remove from favorites'), findsOneWidget);
  });

  testWidgets('shows stickers in smaller contained tiles', (tester) async {
    await _openChat(
      tester,
      client: _AttachmentClient(),
      picker: () async => null,
      mediaSearch: _FakeMediaSearch(),
    );

    await _chooseComposerAction(tester, 'Search stickers');
    await tester.enterText(
      find.byKey(const Key('media-search-sticker')),
      'waves',
    );
    await tester.tap(find.byKey(const Key('media-search-submit')));
    await tester.pumpAndSettle();

    final grid = tester.widget<GridView>(
      find.byKey(const Key('media-search-results')),
    );
    final delegate =
        grid.gridDelegate as SliverGridDelegateWithMaxCrossAxisExtent;
    expect(delegate.maxCrossAxisExtent, 148);
    final preview = tester.widget<Image>(
      find.descendant(
        of: find.byKey(const Key('media-search-result-wave')),
        matching: find.byType(Image),
      ),
    );
    expect(preview.fit, BoxFit.contain);
  });

  testWidgets('stages keyboard GIF content until Send is pressed', (
    tester,
  ) async {
    final client = _AttachmentClient();
    await _openChat(tester, client: client, picker: () async => null);
    final composer = tester.widget<TextField>(
      find.byKey(const Key('message-composer-room-1')),
    );

    composer.contentInsertionConfiguration!.onContentInserted(
      KeyboardInsertedContent(
        mimeType: 'image/gif',
        uri: 'content://keyboard/selected-gif',
        data: Uint8List.fromList([71, 73, 70]),
      ),
    );
    await tester.pumpAndSettle();

    expect(client.sentName, isNull);
    expect(find.byType(InputChip), findsOneWidget);
    await tester.tap(find.byKey(const Key('send-message-room-1')));
    await tester.pumpAndSettle();
    expect(client.sentName, endsWith('.gif'));
    expect(client.sentMimeType, 'image/gif');
    expect(client.sentBytes, Uint8List.fromList([71, 73, 70]));
    expect(find.byType(InputChip), findsNothing);
  });
}

Future<void> _chooseComposerAction(WidgetTester tester, String label) async {
  await tester.tap(find.byTooltip('Add'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

Future<void> _openChat(
  WidgetTester tester, {
  required _AttachmentClient client,
  required Future<ChatAttachment?> Function() picker,
  Future<ChatAttachment?> Function()? photoPicker,
  ComposerActionPinStore? pinStore,
  MediaSearchPort? mediaSearch,
  MediaFavoriteStore? favoriteStore,
  AppearanceSettings? settings,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = settings == null
      ? const Size(800, 900)
      : const Size(375, 812);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(splashFactory: InkRipple.splashFactory),
      home: Scaffold(
        body: AppearanceScope(
          settings: settings ?? AppearanceSettings(),
          child: ChatsPage(
            client: client,
            pickAttachment: picker,
            pickPhoto: photoPicker,
            composerActionPinStore: pinStore,
            mediaSearch: mediaSearch,
            mediaFavoriteStore: favoriteStore ?? _MemoryFavoriteStore(),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const Key('conversation-row-0')));
  await tester.pumpAndSettle();
}

final class _MemoryFavoriteStore implements MediaFavoriteStore {
  List<MediaSearchResult> favorites = const [];
  MediaSearchKind? savedKind;

  @override
  Future<List<MediaSearchResult>> load(MediaSearchKind kind) async => favorites;

  @override
  Future<void> save(
    MediaSearchKind kind,
    List<MediaSearchResult> favorites,
  ) async {
    savedKind = kind;
    this.favorites = List.unmodifiable(favorites);
  }
}

final class _MemoryPinStore implements ComposerActionPinStore {
  List<ComposerAction> actions = const [];

  @override
  Future<List<ComposerAction>> load() async => actions;

  @override
  Future<void> save(List<ComposerAction> actions) async {
    this.actions = List.unmodifiable(actions);
  }
}

final class _FakeMediaSearch implements MediaSearchPort {
  int searches = 0;
  int downloads = 0;
  String? query;
  MediaSearchSafety? safety;

  @override
  bool get isConfigured => true;

  @override
  Future<List<MediaSearchResult>> search({
    required String query,
    required MediaSearchKind kind,
    required MediaSearchSafety safety,
  }) async {
    searches++;
    this.query = query;
    this.safety = safety;
    return [
      MediaSearchResult(
        id: 'wave',
        title: 'A wave',
        previewUri: Uri.parse('https://relay.example/preview/wave'),
        downloadUri: Uri.parse('https://relay.example/download/wave'),
        mimeType: 'image/gif',
        source: 'Brave',
      ),
    ];
  }

  @override
  Future<DownloadedMedia> download(MediaSearchResult result) async {
    downloads++;
    return DownloadedMedia(
      bytes: Uint8List.fromList([71, 73, 70]),
      mimeType: 'image/gif',
    );
  }
}

final class _AttachmentClient implements MatrixClientPort {
  String? sentName;
  String? sentMimeType;
  Uint8List? sentBytes;

  @override
  MatrixClientSnapshot get current => MatrixClientSnapshot(
    phase: MatrixConnectionPhase.ready,
    rooms: [
      MatrixRoom(
        id: 'room-1',
        name: 'Files',
        preview: 'Share a file',
        timestamp: DateTime.utc(2026, 8, 31),
        membership: MatrixRoomMembership.joined,
        unreadCount: 0,
        encrypted: true,
        isDirect: true,
        directUserId: '@alice:example.org',
      ),
    ],
  );

  @override
  Stream<MatrixClientSnapshot> get snapshots => const Stream.empty();

  @override
  Stream<MatrixVerificationPort> get verificationRequests =>
      const Stream.empty();

  @override
  Future<MatrixTimelinePort> openTimeline(String roomId) async =>
      _EmptyTimeline();

  @override
  Future<void> markRead(String roomId) async {}

  @override
  Future<void> setTyping(String roomId, bool typing) async {}

  @override
  Future<void> sendFile({
    required String roomId,
    required String name,
    required Uint8List bytes,
    required String mimeType,
  }) async {
    sentName = name;
    sentMimeType = mimeType;
    sentBytes = bytes;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _EmptyTimeline implements MatrixTimelinePort {
  @override
  List<MatrixMessage> get current => const [];

  @override
  Stream<List<MatrixMessage>> get updates => const Stream.empty();

  @override
  bool get canLoadOlder => false;

  @override
  Future<void> close() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
