# Media search

Open **+ → GIFs & stickers**. Choose a source and edit the copy of your draft. Search submits only that copy. All uses one request per type, so a 100-request hourly test quota allows at most 50 full searches across users. The two rows update independently. A filter limits the next search. Changing sources clears displayed provider results without submitting the query. Automatic composer suggestions require separate GIPHY consent and credentials and pause when another source is selected.

- Brave supplies broad open-web GIF and transparent-sticker results through
  `tool/media_search_relay`. Its secret credential never enters a Trace build.
- GIPHY supplies curated GIFs and stickers through its required direct-client
  API. `TRACE_GIPHY_API_KEY` is therefore an app integration identifier visible
  in the compiled client; it must not be treated as a backend secret.

GIPHY takes priority over the relay when both are configured. No fallback sends the same query to another provider.
- For KLIPY, get a non-ad app key from the [Partner Panel](https://partner.klipy.com/). Select KLIPY, tap the key icon and save the app key on the device. Remove it from that screen at any time. Only the manual picker uses this integration. Search and successful share requests go to KLIPY without Matrix identifiers. Ad-enabled responses aren't supported. Production requires separate provider approval.
- Matrix packs search local metadata. Opening a pack requests images through Matrix. The star enables a room pack across joined rooms using `m.image_pack.rooms`. Trace reads `m.room.image_pack`, legacy `im.ponies.room_emotes`, `im.ponies.emote_rooms` and personal `im.ponies.user_emotes`. Users with state permission can publish their own PNG, GIF or WebP as a new one-image pack. Pack state and original media are not encrypted, even in encrypted rooms.

## Client configuration

Build or run with one or both providers:

```sh
flutter run -d linux \
  --dart-define=TRACE_MEDIA_SEARCH_ENDPOINT=https://media-search.example.org \
  --dart-define=TRACE_GIPHY_API_KEY=your-giphy-app-key
```

`TRACE_MEDIA_SEARCH_ENDPOINT` must be an HTTPS deployment of the relay. See its
README for server environment variables. At least one provider is required for
the search sheet to become active.

## Relay contract

The client calls:

```text
GET /v1/media/search?q=<query>&kind=gif|sticker&safety=open|strict
```

The response is JSON:

```json
{
  "results": [
    {
      "id": "stable-result-id",
      "title": "Result title",
      "previewUrl": "https://relay.example/v1/media/fetch?...",
      "downloadUrl": "https://relay.example/v1/media/fetch?...",
      "mimeType": "image/gif",
      "source": "Brave",
      "width": 480,
      "height": 270
    }
  ]
}
```

Trace currently requests each provider's broadest result set: Brave receives
`safesearch=off` and GIPHY's rating restriction is omitted. This is not a
promise of literally unmoderated content: providers still remove illegal
material and enforce their platform policies.

## Sending and validation

Trace downloads the selected result, accepts only GIF, PNG, WebP, or MP4 media,
limits it to 25 MB, and uploads the bytes to Matrix. Messages do not hotlink the
original result, so they remain available according to the room's Matrix media
retention. Trace sends native pack stickers as `m.sticker` when permitted in unencrypted rooms. In encrypted rooms it reuploads the image through the existing encrypted attachment path.

Search terms and client IP addresses are visible to the contacted provider or
relay. Production relays should avoid query logging, use durable rate limits,
and publish a retention policy.

Only relay favorites store URLs locally. Trace excludes GIPHY and KLIPY from this storage and removes legacy GIPHY URL entries when loading favorites. GIPHY results retain provider order and use direct transient previews. The optional GIPHY Studio SDK has a separate privacy disclosure.

## Android keyboard media

The composer also accepts GIF, PNG, JPEG, and WebP content inserted through
Android's standard rich-content keyboard protocol. This works with any keyboard
that implements Android content insertion and does not require a Trace provider
key. It provides a supported route for content from the separate GIF Keyboard
by Tenor even though Google discontinued the public Tenor developer API in
June 2026. The selected bytes are uploaded to Matrix like other attachments.
