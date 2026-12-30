import 'package:trace/features/calls/application/call_service.dart';
import '../calls/calls_page_test.dart' show FakeCalls;
import 'dart:convert';
import 'package:trace/features/chat/application/configured_media_search_client.dart';
import 'package:giphy_flutter_sdk/dto/giphy_content_request.dart';
import 'package:trace/features/chat/presentation/giphy_picker.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trace/features/chat/application/gif_suggestions.dart';
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel, LogicalKeyboardKey;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trace/core/matrix/matrix_client_port.dart';
import 'package:trace/features/chat/application/attachment_picker.dart';
import 'package:trace/features/chat/application/composer_actions.dart';
import 'package:trace/features/chat/application/media_favorites.dart';
import 'package:trace/features/chat/application/media_search.dart';
import 'package:trace/features/settings/application/appearance_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace/features/chat/presentation/chats_page.dart';

class _ObservedSuggestions extends GifSuggestions {
  _ObservedSuggestions(http.Client Function() client)
    : super(client: client, key: 'dedicated', manualKey: 'manual');
  GifRequest? lastRequest;
  @override
  GifRequest request() => lastRequest = super.request();
}

class _FakeStudio extends GiphyStudio {
  _FakeStudio(this.bytes);
  final Uint8List bytes;
  int starts = 0;
  int downloads = 0;
  final requests = <GiphyContentRequest>{};
  @override
  bool get available => true;
  @override
  Future<void> initialize() async {
    starts++;
  }

  @override
  Widget grid(
    BuildContext context,
    GiphyContentRequest request,
    ValueChanged<StudioMedia> onPick,
  ) {
    requests.add(request);
    return Center(
      child: TextButton(
        onPressed: () => onPick((
          url: 'https://media.giphy.com/fixture.gif',
          creator: 'fixture',
        )),
        child: const Text('Select fixture'),
      ),
    );
  }

  @override
  http.Client client() => MockClient((r) async {
    downloads++;
    return http.Response.bytes(
      bytes,
      200,
      headers: {'content-type': 'image/gif'},
    );
  });
}

final _testGif = base64Decode(
  'R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==',
);

Future<void> _tapResult(WidgetTester tester, {bool sticker = false}) async {
  await tester.tap(
    find.byKey(
      Key(
        sticker
            ? 'media-search-result-wave-sticker'
            : 'media-search-result-wave',
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(find.byKey(const Key('send-reviewed-media')), findsNothing);
}

void main() {
  testWidgets(
    'Matrix sticker favorites reload by account and pack without copying external media',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      MediaSearchResult example(String pack) => MediaSearchResult(
        id: 'wave',
        title: 'Synthetic',
        source: 'room',
        mimeType: 'image/png',
        previewUri: Uri.parse('mxc://example.org/a'),
        downloadUri: Uri.parse('mxc://example.org/a'),
        pack: (room: '!r:example.org', key: pack),
      );
      final item = example('a');
      await PackFavorites('alice').toggle(item);
      final restored = PackFavorites('alice'), other = PackFavorites('bob');
      await restored.ready;
      await other.ready;
      expect(restored.contains(item), isTrue);
      expect(restored.contains(example('b')), isFalse);
      expect(other.contains(item), isFalse);
      await restored.toggle(item);
      final after = PackFavorites('alice');
      await after.ready;
      expect(after.contains(item), isFalse);
    },
  );
  testWidgets('SDK All sends tapped type once and retains a failed draft', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final studio = _FakeStudio(_testGif);
    final client = _AttachmentClient()..failSend = true;
    await _openChat(
      tester,
      client: client,
      picker: () async => null,
      settings: AppearanceSettings(),
      studio: studio,
      mediaSearch: _FakeMediaSearch()..configured = false,
    );
    final draft = find.byKey(const Key('message-composer-room-1'));
    await tester.enterText(draft, 'Random');
    for (final fail in [true, false]) {
      client.failSend = fail;
      await _chooseComposerAction(tester, 'GIFs & stickers');
      expect(find.text('Select fixture'), findsNWidgets(2));
      final tap = tester
          .widget<TextButton>(
            find.widgetWithText(TextButton, 'Select fixture').at(fail ? 0 : 1),
          )
          .onPressed!;
      tap();
      tap();
      await tester.pumpAndSettle();
      expect(studio.downloads, fail ? 1 : 2);
      expect(client.sendCount, fail ? 1 : 2);
      expect(
        tester.widget<TextField>(draft).controller!.text,
        fail ? 'Random' : '',
      );
      if (fail) {
        expect(client.sentName, isNull);
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
      }
    }
    expect(client.sentName, 'sticker-giphy.gif');
    expect(client.sentMimeType, 'image/gif');
  });
  testWidgets('room menu calls the same voice service and keeps the draft', (
    tester,
  ) async {
    final client = _DialClient();
    await _openChat(
      tester,
      client: client,
      picker: () async => null,
      settings: AppearanceSettings(),
    );
    final field = find.byKey(const Key('message-composer-room-1'));
    await tester.enterText(field, 'test draft');
    await tester.tap(find.byTooltip('Room actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Call'));
    await tester.pumpAndSettle();
    expect(client.calls.startedRoom, 'room-1');
    expect(tester.widget<TextField>(field).controller!.text, 'test draft');
  });

  testWidgets(
    'All debounces one pair after rapid edits, switching providers keeps edited copy private',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = AppearanceSettings();
      addTearDown(settings.dispose);
      final media = _FakeMediaSearch();
      await _openChat(
        tester,
        client: _AttachmentClient(),
        picker: () async => null,
        mediaSearch: media,
        settings: settings,
      );
      final draft = find.byKey(const Key('message-composer-room-1'));
      await tester.enterText(draft, 'Wie schön ist das?');
      await _chooseComposerAction(tester, 'GIFs & stickers');
      final field = find.byKey(const Key('media-search-gif'));
      expect(
        tester.widget<TextField>(field).controller!.text,
        'Wie schön ist das?',
      );
      for (final query in ['Wie', 'Wie schön x', 'Wie schön']) {
        await tester.enterText(field, query);
        await tester.pump(const Duration(milliseconds: 120));
      }
      expect(media.searches, 0);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(media.searches, 2);
      expect(find.byKey(const Key('results-gif')), findsOneWidget);
      expect(find.byKey(const Key('results-sticker')), findsOneWidget);
      await tester.enterText(field, '');
      await tester.pump();
      expect(find.byKey(const Key('results-gif')), findsNothing);
      await tester.enterText(field, 'Wie schön');
      for (final provider in ['KLIPY', 'Matrix packs']) {
        await tester.tap(find.byKey(const Key('media-provider')));
        await tester.pump(const Duration(milliseconds: 260));
        await tester.tap(find.text(provider).last);
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(field).controller!.text, 'Wie schön');
        expect(media.searches, 2);
      }
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(draft).controller!.text,
        'Wie schön ist das?',
      );
    },
  );
  for (final sticker in [false, true]) {
    testWidgets(
      'direct GIPHY sends once, including stale KLIPY fallback $sticker',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        FlutterSecureStorage.setMockInitialValues({});
        final settings = AppearanceSettings();
        if (sticker) settings.selectMediaProvider('klipy');
        addTearDown(settings.dispose);
        final client = _AttachmentClient();
        final requests = <String>[];
        final httpClient = MockClient((r) async {
          if (r.url.host == 'media.giphy.com') {
            return http.Response.bytes(
              _testGif,
              200,
              headers: {'content-type': 'image/gif'},
            );
          }
          final kind = r.url.pathSegments[1];
          requests.add('$kind/${r.url.queryParameters['q']}');
          final id = kind == 'stickers' ? 'wave-sticker' : 'wave';
          final image = {'url': 'https://media.giphy.com/$id.gif'};
          return http.Response(
            jsonEncode({
              'data': [
                {
                  'id': id,
                  'title': 'A wave',
                  'images': {'original': image, 'fixed_width_small': image},
                },
              ],
            }),
            200,
          );
        });
        await _openChat(
          tester,
          client: client,
          picker: () async => null,
          settings: settings,
          mediaSearch: ConfiguredMediaSearchClient(
            giphy: GiphyMediaSearchClient(
              apiKey: 'fixture',
              httpClient: httpClient,
            ),
          ),
        );
        final draft = find.byKey(const Key('message-composer-room-1'));
        await tester.enterText(draft, 'Test');
        await _chooseComposerAction(tester, 'GIFs & stickers');
        expect(find.textContaining('Tap a result to send'), findsOneWidget);
        await tester.enterText(
          find.byKey(const Key('media-search-gif')),
          'Random',
        );
        if (sticker) {
          expect(requests, isEmpty);
        } else {
          expect(requests, unorderedEquals(['gifs/Test', 'stickers/Test']));
          requests.clear();
        }
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pumpAndSettle();
        expect(requests, unorderedEquals(['gifs/Random', 'stickers/Random']));
        final tile = find.byKey(
          Key(
            sticker
                ? 'media-search-result-wave-sticker'
                : 'media-search-result-wave',
          ),
        );
        await tester.longPress(tile);
        await tester.pump();
        expect(client.sendCount, 0);
        final tap = tester.widget<InkWell>(tile).onTap!;
        tap();
        tap();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('send-reviewed-media')), findsNothing);
        expect(client.sendCount, 1);
        expect(client.sentName, sticker ? 'sticker-A-wave.gif' : 'A-wave.gif');
        expect(tester.widget<TextField>(draft).controller!.text, isEmpty);
        expect(settings.mediaProvider, sticker ? 'klipy' : 'primary');
      },
    );
  }
  for (final sticker in [false, true]) {
    testWidgets(
      'manual ${sticker ? 'sticker' : 'GIF'} searches a separate draft copy and only replaces after success',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final client = _AttachmentClient();
        final search = _FakeMediaSearch();
        final settings = AppearanceSettings();
        addTearDown(settings.dispose);
        await _openChat(
          tester,
          client: client,
          picker: () async => null,
          settings: settings,
          mediaSearch: search,
        );
        final field = find.byKey(const Key('message-composer-room-1'));
        final controller = tester.widget<TextField>(field).controller!;
        const label = 'GIFs & stickers';
        final query = find.byKey(const Key('media-search-gif'));
        final draft = sticker ? 'Random' : 'Test';
        final edited = sticker ? 'Test' : 'Random';
        await tester.enterText(field, draft);
        controller.selection = const TextSelection.collapsed(offset: 2);
        await tester.pump();
        await _chooseComposerAction(tester, label);
        expect(tester.widget<TextField>(query).controller!.text, draft);
        expect(search.searches, 0);
        await tester.enterText(query, edited);
        expect(controller.text, draft);
        final other = find.byKey(const Key('media-search-gif'));
        await tester.tap(find.text(sticker ? 'GIFs' : 'Stickers'));
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(other).controller!.text, edited);
        await tester.enterText(other, 'A new phrase');
        await tester.tap(find.text(sticker ? 'Stickers' : 'GIFs'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(query).controller!.text,
          'A new phrase',
        );
        final count = search.searches;
        expect(find.textContaining('outside chat encryption'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(controller.text, draft);
        expect(controller.selection.baseOffset, 2);
        expect(search.searches, count);
        Future<void> searchAgain() async {
          await _chooseComposerAction(tester, label);
          expect(tester.widget<TextField>(query).controller!.text, draft);
          await tester.enterText(query, edited);
          await tester.tap(find.text(sticker ? 'GIFs' : 'Stickers'));
          await tester.pumpAndSettle();
          expect(tester.widget<TextField>(other).controller!.text, edited);
          await tester.tap(find.byKey(const Key('media-search-submit')));
          await tester.pump(const Duration(milliseconds: 250));
          await tester.pumpAndSettle();

          expect(search.query, edited);
        }

        await searchAgain();
        await tester.tap(find.byTooltip('Close'));
        await tester.pumpAndSettle();
        expect(controller.text, draft);
        expect(controller.selection.baseOffset, 2);
        await searchAgain();
        client.failSend = true;
        await _tapResult(tester, sticker: !sticker);
        expect(client.sentName, isNull);
        expect(controller.text, draft);
        expect(controller.selection.baseOffset, 2);
        expect(find.textContaining('Media was not sent'), findsOneWidget);
        expect(
          find.byKey(const Key('composer-action-menu')).hitTestable(),
          findsOneWidget,
        );
        client.failSend = false;
        await searchAgain();
        client.pendingSend = Completer<void>();
        await tester.tap(
          find.byKey(
            Key(
              sticker
                  ? 'media-search-result-wave'
                  : 'media-search-result-wave-sticker',
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 500));
        expect(controller.text, draft);
        if (sticker) {
          await tester.enterText(field, 'New draft');
        }
        client.pendingSend!.complete();
        await tester.pumpAndSettle();
        expect(client.sentName, sticker ? 'A-wave.gif' : 'sticker-A-wave.gif');
        expect(controller.text, sticker ? 'New draft' : '');
      },
    );
  }
  testWidgets('SDK-only composer opens search directly and keeps edits local', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final studio = _FakeStudio(_testGif);
    final client = _AttachmentClient();
    await _openChat(
      tester,
      client: client,
      picker: () async => null,
      settings: AppearanceSettings(),
      studio: studio,
      mediaSearch: _FakeMediaSearch()..configured = false,
    );
    final draft = find.byKey(const Key('message-composer-room-1'));
    await tester.enterText(draft, 'Wie schön ist das?');
    await _chooseComposerAction(tester, 'GIFs & stickers');
    expect(find.text('Open GIPHY?'), findsNothing);
    final query = find.byKey(const Key('studio-query'));
    expect(
      tester.widget<TextField>(query).controller!.text,
      'Wie schön ist das?',
    );
    await tester.enterText(query, 'Random');
    await tester.pumpAndSettle();
    expect(studio.requests.map((r) => r.searchQuery), [
      'Wie schön ist das?',
      'Wie schön ist das?',
    ]);
    await tester.tap(find.byTooltip('Search'));
    await tester.pumpAndSettle();
    expect(
      studio.requests.where((r) => r.searchQuery == 'Random'),
      hasLength(2),
    );
    await tester.tap(find.byTooltip('Other media sources'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('media-search-gif')))
          .controller!
          .text,
      'Random',
    );
    Navigator.of(
      tester.element(find.byKey(const Key('media-search-gif'))),
    ).pop();
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(draft).controller!.text,
      'Wie schön ist das?',
    );
    expect(client.sentName, isNull);
  });
  testWidgets(
    'Studio opens directly, waits for Animate and sends on selection',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final fixture = await rootBundle.load('assets/sparks/lab.gif');
      final studio = _FakeStudio(
        fixture.buffer.asUint8List(
          fixture.offsetInBytes,
          fixture.lengthInBytes,
        ),
      );
      final client = _AttachmentClient();
      final manual = _FakeMediaSearch();
      await _openChat(
        tester,
        client: client,
        picker: () async => null,
        settings: AppearanceSettings(),
        studio: studio,
        mediaSearch: manual,
      );
      final field = find.byKey(const Key('message-composer-room-1'));
      await tester.enterText(field, 'Hello fixture');
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
      expect(find.text('Animate text · Emoji').hitTestable(), findsOneWidget);
      await tester.tap(find.text('GIPHY Studio'));
      await tester.pumpAndSettle();
      expect(find.text('Open GIPHY?'), findsNothing);
      expect(studio.starts, 1);
      final query = find.byKey(const Key('studio-query'));
      expect(tester.widget<TextField>(query).controller!.text, 'Hello fixture');
      await tester.enterText(query, 'A new phrase');
      for (final mode in ['GIFs', 'Stickers', 'GIFs', 'Animate text']) {
        await tester.ensureVisible(find.text(mode));
        await tester.pumpAndSettle();
        await tester.tap(find.text(mode));
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(query).controller!.text,
          'A new phrase',
        );
        expect(studio.requests, isEmpty);
      }
      await tester.tap(find.text('Use draft'));
      await tester.pump();
      expect(tester.widget<TextField>(query).controller!.text, 'Hello fixture');
      expect(studio.requests, isEmpty);
      await tester.tap(find.text('Animate'));
      await tester.pumpAndSettle();
      expect(
        studio.requests.single.requestType,
        GiphyContentRequestType.animate,
      );
      expect(studio.requests.single.searchQuery, 'Hello fixture');
      expect(studio.downloads, 0);
      await tester.tap(find.text('Emoji'));
      await tester.pumpAndSettle();
      expect(studio.requests.last.requestType, GiphyContentRequestType.emoji);
      expect(studio.requests.last.searchQuery, isNull);
      await tester.tap(find.text('Select fixture'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('studio-send')), findsNothing);
      expect(client.sentName, 'sticker-giphy.gif');
      expect(client.sentBytes, studio.bytes);
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      expect(manual.searches, 0);
      expect(manual.downloads, 0);
    },
  );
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
    await tester.longPress(find.text('GIFs & stickers'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('pinned-composer-actions')), findsOneWidget);
    expect(
      find.byKey(const Key('pinned-composer-action-gifSearch')),
      findsOneWidget,
    );
    expect(pinStore.actions, [ComposerAction.gifSearch]);
  });

  testWidgets(
    'online GIFs require opt-in, an eligible edit and explicit send',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final calls = <Uri>[];
      final fixture = await rootBundle.load('assets/sparks/lab.gif');
      final gif = fixture.buffer.asUint8List(
        fixture.offsetInBytes,
        fixture.lengthInBytes,
      );
      var now = DateTime.utc(2026);
      final refresh = Completer<void>();
      final provider = GifSuggestions(
        clock: () => now,
        key: 'dedicated',
        manualKey: 'manual',
        client: () => MockClient((request) async {
          calls.add(request.url);
          if (request.url.host == 'api.giphy.com') {
            final query = request.url.queryParameters['q'];
            if (query == 'a quokka jumps high') {
              await refresh.future;
            }
            if (query == 'Offline now') throw http.ClientException('offline');
            if (query == 'Empty result') {
              return http.Response(
                '{"data":[]}',
                200,
                headers: {'content-type': 'application/json'},
              );
            }
            return http.Response(
              jsonEncode({
                'data': [
                  for (final id in ['first', 'second'])
                    {
                      'title': id,
                      if (id == 'second')
                        'alt_text': query == 'Rain today' ? 'Penguin' : query,
                      'username': 'synthetic',
                      'images': {
                        'fixed_width_small_still': {
                          'url':
                              'https://media0.giphy.com/$id/still.gif?keep=1',
                        },
                        'original': {
                          'url': 'https://media0.giphy.com/$id/full.gif?keep=1',
                        },
                      },
                    },
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response.bytes(
            gif,
            200,
            headers: {'content-type': 'image/gif'},
          );
        }),
      );
      final settings = AppearanceSettings(gifSource: provider)
        ..setMediaSuggestions(true);
      addTearDown(settings.dispose);
      final manual = _FakeMediaSearch();
      final client = _AttachmentClient();
      await _openChat(
        tester,
        client: client,
        picker: () async => null,
        mediaSearch: manual,
        settings: settings,
      );
      final field = find.byKey(const Key('message-composer-room-1'));
      for (final word in ['Test', 'Random', 'some text']) {
        await tester.enterText(field, word);
        await tester.pump(const Duration(seconds: 2));
      }
      expect(calls, isEmpty);
      settings.setOnlineGifs(true);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));
      expect(calls, isEmpty);
      for (final draft in [
        'Passcode',
        'Secret',
        'Verification',
        '12345',
        'secret token',
        'foo@example.org',
        'https://example.org',
        'key 123',
      ]) {
        await tester.enterText(field, draft);
        await tester.pump(const Duration(seconds: 1));
      }
      expect(calls, isEmpty);
      for (final draft in ['Offline now', 'Empty result', 'Rain today']) {
        await tester.enterText(field, draft);
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        expect(calls.single.path, '/v1/gifs/search');
        expect(find.byKey(const Key('online-gifs')), findsNothing);
        expect(find.byKey(const Key('media-ideas')), findsNothing);
        calls.clear();
        now = now.add(const Duration(seconds: 16));
      }
      for (final word in [
        'Test',
        'Random',
        'Happy dancing cats',
        'Wie schön ist DAS',
        'Hello 世界',
      ]) {
        await tester.enterText(field, word);
        await tester.pump(const Duration(milliseconds: 599));
        expect(calls, isEmpty);
        await tester.pump(const Duration(milliseconds: 2));
        await tester.pump();
        expect(calls.first.queryParameters['q'], word);
        expect(calls.map((uri) => uri.path), [
          '/v1/gifs/search',
          '/first/still.gif',
          '/second/still.gif',
        ]);
        for (final i in [0, 1]) {
          final image = tester.widget<Image>(
            find.descendant(
              of: find.byKey(Key('online-gif-$i')),
              matching: find.byType(Image),
            ),
          );
          expect((image.image as MemoryImage).bytes, gif);
        }
        expect(client.sentName, isNull);
        await tester.enterText(field, '$word!! ');
        await tester.pump(const Duration(seconds: 1));
        expect(calls, hasLength(3));
        expect(find.byKey(const Key('online-gifs')), findsOneWidget);
        await tester.enterText(field, '');
        await tester.pump();
        expect(find.byKey(const Key('online-gifs')), findsNothing);
        calls.clear();
        now = now.add(const Duration(seconds: 16));
      }
      await tester.enterText(field, 'Cancel');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.enterText(field, '');
      await tester.pump(const Duration(seconds: 1));
      expect(calls, isEmpty);
      for (final draft in ['a test', 'a rand', 'a random', 'a quokka']) {
        await tester.enterText(field, draft);
        await tester.pump(const Duration(milliseconds: 180));
      }
      expect(calls, isEmpty);
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pump();
      expect(calls.map((url) => url.path), [
        '/v1/gifs/search',
        '/first/still.gif',
        '/second/still.gif',
      ]);
      expect(calls.first.queryParameters, {
        'api_key': 'dedicated',
        'q': 'a quokka',
        'rating': 'g',
        'limit': '5',
      });
      expect(calls.last.query, 'keep=1');
      expect(manual.searches, 0);
      expect(find.byKey(const Key('media-ideas')), findsNothing);
      expect(find.byKey(const Key('online-gifs')), findsOneWidget);
      expect(find.bySemanticsLabel('Powered by GIPHY'), findsOneWidget);
      final first = find.byKey(const Key('online-gif-0'));
      final images = find.descendant(of: first, matching: find.byType(Image));
      expect(tester.widget<Image>(images).semanticLabel, 'first');
      final transient = tester.widget<Image>(images).image;
      expect(imageCache.containsKey(transient), isFalse);
      await tester.tap(first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 350)),
      );
      await tester.pump();
      expect(calls.last.path, '/first/full.gif');
      expect(find.byKey(const Key('send-online-gif')), findsNothing);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(client.sentName, 'giphy.gif');
      expect(find.byKey(const Key('online-gifs')), findsNothing);
      expect(client.sentBytes, gif);
      expect(manual.downloads, 0);
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      calls.clear();
      now = now.add(const Duration(seconds: 16));
      await tester.enterText(field, 'a quokka ');
      await tester.pump(const Duration(milliseconds: 349));
      expect(calls, isEmpty);
      await tester.pump(const Duration(milliseconds: 2));
      await tester.pump();
      expect(calls, hasLength(3));
      final row = find.byKey(const Key('online-gifs'));
      expect(row, findsOneWidget);
      final previous = tester.widget<Image>(images).image;
      calls.clear();
      await tester.enterText(field, 'a quokka jumps');
      await tester.pump(const Duration(seconds: 1));
      expect(tester.widget<Image>(images).image, previous);
      expect(calls, isEmpty);
      await tester.enterText(field, 'a quokka jumps high!');
      await tester.pump(const Duration(seconds: 1));
      expect(calls, isEmpty);
      now = now.add(const Duration(seconds: 16));
      await tester.pump(const Duration(seconds: 15));
      await tester.pump();
      expect(calls.first.queryParameters['q'], 'a quokka jumps high');
      expect(calls, hasLength(1));
      expect(tester.widget<Image>(images).image, previous);
      await tester.pump(const Duration(milliseconds: 401));
      expect(tester.widget<Image>(images).image, previous);
      refresh.complete();
      await tester.pump();
      await tester.pump();
      expect(calls, hasLength(3));
      expect(row, findsOneWidget);
      await tester.enterText(field, 'Winter snow');
      await tester.pump();
      expect(row, findsNothing);
      calls.clear();
      settings.setOnlineStickers(true);
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      now = now.add(const Duration(seconds: 16));
      await tester.enterText(field, 'Hallo,   du schöne Welt!');
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(calls.first.path, '/v1/stickers/search');
      expect(calls.first.queryParameters['q'], 'Hallo du schöne Welt');
      expect(find.byKey(const Key('online-gif-0')), findsOneWidget);
      settings.setOnlineGifs(false);
      await tester.pumpAndSettle();
      calls.clear();
      await tester.enterText(field, 'a private draft');
      await tester.pump(const Duration(seconds: 18));
      expect(calls, isEmpty);
      expect(find.byKey(const Key('media-ideas')), findsNothing);
      await tester.enterText(field, '');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('online-gifs')), findsNothing);
    },
  );

  testWidgets(
    'opening a manual picker cancels active suggestions without replaying the draft',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final delayed = Completer<http.Response>();
      final terms = <String?>[];
      final source = _ObservedSuggestions(
        () => MockClient((r) async {
          terms.add(r.url.queryParameters['q']);
          return delayed.future;
        }),
      );
      final settings = AppearanceSettings(gifSource: source)
        ..setMediaSuggestions(true)
        ..setOnlineGifs(true);
      addTearDown(settings.dispose);
      final manual = _FakeMediaSearch();
      await _openChat(
        tester,
        client: _AttachmentClient(),
        picker: () async => null,
        mediaSearch: manual,
        settings: settings,
      );
      final field = find.byKey(const Key('message-composer-room-1'));
      await tester.enterText(field, 'Test');
      await tester.pump(const Duration(seconds: 1));
      expect(terms, ['Test']);
      expect(source.lastRequest!.closed, isFalse);
      await _chooseComposerAction(tester, 'GIFs & stickers');
      expect(source.lastRequest!.closed, isTrue);
      delayed.complete(
        http.Response(
          '{"data":[]}',
          200,
          headers: {'content-type': 'application/json'},
        ),
      );
      await tester.pump();
      await tester.enterText(
        find.byKey(const Key('media-search-gif')),
        'Random',
      );
      await tester.tap(find.byKey(const Key('media-search-submit')));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();

      expect(manual.query, 'Random');
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 7));
      expect(terms, ['Test']);
      expect(tester.widget<TextField>(field).controller!.text, 'Test');
    },
  );

  testWidgets('stale suggestions and 429 cannot consume or block manual search', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    var now = DateTime.utc(2026);
    final calls = <Uri>[];
    final delayed = Completer<http.Response>();
    final source = GifSuggestions(
      key: 'dedicated',
      manualKey: 'manual',
      clock: () => now,
      client: () => MockClient((r) async {
        calls.add(r.url);
        if (calls.length == 1) return delayed.future;
        return http.Response('', 429);
      }),
    );
    final settings = AppearanceSettings(gifSource: source)
      ..setMediaSuggestions(true)
      ..setOnlineGifs(true);
    addTearDown(settings.dispose);
    final manual = _FakeMediaSearch();
    await _openChat(
      tester,
      client: _AttachmentClient(),
      picker: () async => null,
      mediaSearch: manual,
      settings: settings,
    );
    final field = find.byKey(const Key('message-composer-room-1'));
    for (final word in ['test', 'random', 'random', 'unusual']) {
      now = now.add(const Duration(seconds: 20));
      await tester.enterText(field, 'example $word');
      await tester.pump(const Duration(seconds: 1));
      if (word == 'test') {
        await tester.enterText(field, 'example changing');
        delayed.complete(
          http.Response(
            '{"data":[{"images":{"original":{"url":"https://media.giphy.com/1.gif"},"fixed_width_small_still":{"url":"https://media.giphy.com/2.gif"}}}]}',
            200,
            headers: {'content-type': 'application/json'},
          ),
        );
        await tester.pump();
      }
    }
    expect(calls.map((u) => u.queryParameters['q']), [
      'example test',
      'example random',
    ]);
    expect(find.byKey(const Key('online-gifs')), findsNothing);
    expect(find.byKey(const Key('media-ideas')), findsNothing);
    expect(manual.searches, 0);
    await _chooseComposerAction(tester, 'GIFs & stickers');
    await tester.enterText(find.byKey(const Key('media-search-gif')), 'waves');
    await tester.tap(find.byKey(const Key('media-search-submit')));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();

    expect(manual.searches, 2);
    expect(manual.query, 'waves');
    await tester.pump(const Duration(seconds: 7));
    expect(calls.length, 2);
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
        await tester.enterText(field, 'private $i zyxq${i}zz');
        await tester.pump();
        expect(strip, findsNothing);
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
    for (final draft in ['Test', 'Random', 'Zimmerquux']) {
      await tester.enterText(field, draft);
      await tester.pump(const Duration(seconds: 1));
      expect(strip, findsNothing);
      expect(find.byKey(const Key('online-gifs')), findsNothing);
    }
    await tester.enterText(field, '');
    await tester.pumpAndSettle();
    expect(strip, findsNothing);
    expect(media.searches, 0);
    expect(media.downloads, 0);
    expect(client.sentName, isNull);
    await _chooseComposerAction(tester, 'GIFs & stickers');
    await tester.enterText(find.byKey(const Key('media-search-gif')), 'waves');
    await tester.tap(find.byKey(const Key('media-search-submit')));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(media.searches, 2);
    expect(media.query, 'waves');
    expect(media.downloads, 0);
    expect(client.sentName, isNull);
    await _tapResult(tester);
    expect(media.downloads, 1);
    expect(client.sentName, 'A-wave.gif');
    await tester.enterText(field, 'another private draft');
    await tester.pump();
    expect(strip, findsNothing);
    expect(media.searches, 2);
    expect(media.downloads, 1);
    settings.setMediaSuggestions(false);
    await tester.pumpAndSettle();
    expect(strip, findsNothing);
  });

  testWidgets(
    'local favorites persist across sheets, never send on hold and respect room changes',
    (tester) async {
      final settings = AppearanceSettings()..mediaSuggestions = true;
      addTearDown(settings.dispose);
      final media = _FakeMediaSearch()..configured = false;
      final client = _AttachmentClient();
      final updates = StreamController<MatrixClientSnapshot>.broadcast();
      addTearDown(updates.close);
      client.updates = updates.stream;
      await _openChat(
        tester,
        client: client,
        picker: () async => null,
        mediaSearch: media,
        settings: settings,
      );
      final field = find.byKey(const Key('message-composer-room-1'));
      await tester.enterText(field, 'Test');
      await tester.pump();
      final lab = find.byKey(const Key('local-sticker-lab'));
      final send = find.byKey(const Key('send-suggested-sticker'));
      await _chooseComposerAction(tester, 'Local stickers');
      await tester.longPress(lab);
      await tester.pumpAndSettle();
      expect(client.sentName, isNull);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await _chooseComposerAction(tester, 'Local stickers');
      await tester.tap(find.text('Favorites'));
      await tester.pumpAndSettle();
      expect(lab, findsOneWidget);
      expect(find.byKey(const Key('local-sticker-dice')), findsNothing);
      await tester.longPress(lab);
      await tester.pumpAndSettle();
      expect(lab, findsNothing);
      expect(client.sentName, isNull);
      await tester.tap(find.text('Local stickers').last);
      await tester.pumpAndSettle();
      await tester.tap(lab);
      await tester.pumpAndSettle();
      expect(send, findsNothing);
      expect(client.sentName, 'sticker-lab.gif');
      expect(client.sentMimeType, 'image/gif');
      expect(client.sentBytes!.take(3), [71, 73, 70]);
      expect(tester.widget<TextField>(field).controller!.text, 'Test');
      client.sentName = null;
      // The send confirmation temporarily covers the Add button.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.enterText(field, 'Random');
      await tester.pump();
      await _chooseComposerAction(tester, 'Local stickers');
      client.room = 'room-2';
      updates.add(client.current);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('local-sticker-dice')));
      await tester.pumpAndSettle();
      expect(client.sentName, isNull);
      expect(find.byKey(const Key('media-ideas')), findsNothing);
      expect(media.searches, 0);
      expect(media.downloads, 0);
    },
  );

  testWidgets(
    'manual provider throttling does not create fallback suggestions',
    (tester) async {
      final settings = AppearanceSettings()..mediaSuggestions = true;
      addTearDown(settings.dispose);
      final media = _FakeMediaSearch()..throttled = true;
      final client = _AttachmentClient();
      await _openChat(
        tester,
        client: client,
        picker: () async => null,
        mediaSearch: media,
        settings: settings,
      );
      await _chooseComposerAction(tester, 'GIFs & stickers');
      await tester.enterText(
        find.byKey(const Key('media-search-gif')),
        'waves',
      );
      await tester.tap(find.byKey(const Key('media-search-submit')));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
      expect(find.text('HTTP 429'), findsNWidgets(2));
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('message-composer-room-1')),
        'Random',
      );
      await tester.pump(const Duration(seconds: 5));
      expect(find.byKey(const Key('online-gifs')), findsNothing);
      expect(media.searches, 2);
      expect(media.downloads, 0);
      expect(client.sentName, isNull);
    },
  );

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

    await _chooseComposerAction(tester, 'GIFs & stickers');
    expect(find.text('Open web search'), findsNothing);
    await tester.enterText(find.byKey(const Key('media-search-gif')), 'waves');
    await tester.tap(find.byKey(const Key('media-search-submit')));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    await _tapResult(tester);

    expect(mediaSearch.query, 'waves');
    expect(mediaSearch.safety, MediaSearchSafety.open);
    expect(client.sentName, 'A-wave.gif');
    expect(client.sentMimeType, 'image/gif');
    expect(client.sentBytes, _testGif);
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

    await _chooseComposerAction(tester, 'GIFs & stickers');
    await tester.enterText(find.byKey(const Key('media-search-gif')), 'waves');
    await tester.tap(find.byKey(const Key('media-search-submit')));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('media-favorite-wave')));
    await tester.pump();

    expect(find.byTooltip('Favorites (1)'), findsOneWidget);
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

    await _chooseComposerAction(tester, 'GIFs & stickers');
    await tester.enterText(find.byKey(const Key('media-search-gif')), 'waves');
    await tester.tap(find.byKey(const Key('media-search-submit')));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();

    final grid = tester.widget<GridView>(
      find.byKey(const Key('results-sticker')),
    );
    final delegate =
        grid.gridDelegate as SliverGridDelegateWithMaxCrossAxisExtent;
    expect(delegate.maxCrossAxisExtent, 148);
    final preview = tester.widget<Image>(
      find.descendant(
        of: find.byKey(const Key('media-search-result-wave-sticker')),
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
        data: _testGif,
      ),
    );
    await tester.pumpAndSettle();

    expect(client.sentName, isNull);
    expect(find.byType(InputChip), findsOneWidget);
    await tester.tap(find.byKey(const Key('send-message-room-1')));
    await tester.pumpAndSettle();
    expect(client.sentName, endsWith('.gif'));
    expect(client.sentMimeType, 'image/gif');
    expect(client.sentBytes, _testGif);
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
  GiphyStudio? studio,
  AppearanceSettings? settings,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = settings == null
      ? const Size(800, 900)
      : const Size(375, 812);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    StudioScope(
      studio: studio ?? GiphyStudio.device,
      child: MaterialApp(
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
  bool get isConfigured => configured;
  bool configured = true;
  bool throttled = false;

  @override
  Future<List<MediaSearchResult>> search({
    required String query,
    required MediaSearchKind kind,
    required MediaSearchSafety safety,
  }) async {
    searches++;
    if (throttled) throw const MediaSearchException("HTTP 429");
    this.query = query;
    this.safety = safety;
    return [
      MediaSearchResult(
        id: kind == MediaSearchKind.gif ? 'wave' : 'wave-sticker',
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
    return DownloadedMedia(bytes: _testGif, mimeType: 'image/gif');
  }
}

final class _DialClient extends _AttachmentClient implements CallingClientPort {
  @override
  final FakeCalls calls = FakeCalls();
}

class _AttachmentClient implements MatrixClientPort {
  Completer<void>? pendingSend;
  int sendCount = 0;
  bool failSend = false;
  String room = 'room-1';
  Stream<MatrixClientSnapshot> updates = const Stream.empty();
  String? sentName;
  String? sentMimeType;
  Uint8List? sentBytes;

  @override
  MatrixClientSnapshot get current => MatrixClientSnapshot(
    phase: MatrixConnectionPhase.ready,
    rooms: [
      MatrixRoom(
        id: room,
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
  Stream<MatrixClientSnapshot> get snapshots => updates;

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
    sendCount++;
    if (failSend) throw Exception('Synthetic upload failed');
    await pendingSend?.future;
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
