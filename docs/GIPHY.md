# GIPHY on mobile

Create **two new repository secrets** under [Trace → Settings → Secrets and variables → Actions](https://github.com/khonager/Trace/settings/secrets/actions). Copy the values from the existing GIPHY dashboard entries. These are Android API credentials, separate from the SDK credentials.

| Repository secret | Existing GIPHY entry |
| --- | --- |
| `TRACE_GIPHY_ANDROID_MANUAL_API_KEY` | Trace live API |
| `TRACE_GIPHY_ANDROID_AUTOMATIC_API_KEY` | Trace Android API |

Leave `TRACE_GIPHY_SDK_ANDROID_KEY` (Trace Android SDK), `TRACE_GIPHY_SDK_IOS_KEY` (Trace iOS SDK) and `TRACE_GIPHY_SUGGESTIONS_IOS_KEY` (Trace iOS API) unchanged.

The new Android pair takes priority only when both entries are present, differ from one another, and differ from all three other integrations. Otherwise Android falls back to the existing manual `TRACE_GIPHY_API_KEY` if safe and disables automatic searches. The Android workflow ignores the old `TRACE_GIPHY_SUGGESTIONS_ANDROID_KEY` repository secret. Its name remains an internal Dart build setting for compatibility.

### Verify before publishing

Run the [Android workflow](https://github.com/khonager/Trace/actions/workflows/android.yml) on `unstable` with **Check media key separation without building or publishing** selected, or use GitHub CLI.

```sh
gh workflow run android.yml --repo khonager/Trace --ref unstable -f check_only=true
```

In **Check mobile media configuration**, look for `ANDROID_PAIR ready=true`. The check reports only presence and separation. It cannot verify dashboard labels, API authorization or provider responses. If dispatch is unavailable, a push to unstable with `[media-check-only]` in its head commit message also skips signing and publication. After verification, a normal Android run on unstable builds and publishes the new configuration.

The build checks for duplicate values across these integrations and the manual key. Each app includes only its platform's client configuration. A rebuild is needed after any key change. Client keys can be recovered from a binary. Never use server credentials. The simulator login smoke check uses no provider keys.

## Manual draft replacement

In a chat, choose **Add → Search GIFs** or **Search stickers**. The search box starts with an editable copy of your draft. Opening it and editing it make no search requests. Review the query before choosing **Share and search**. The configured providers may include GIPHY and an open-web relay. Search terms go outside Matrix encryption.

Tap a result to preview it. **Replace draft and send** uploads the selected file and clears the unchanged draft only after the send succeeds. Back, cancel, failed sends and edits made during upload preserve the draft. When a reply or staged attachment is present, **Send to chat** keeps the draft. Manual search works independently of automatic recommendations.

## GIPHY Studio

Open a chat and select **Add → GIPHY Studio**. The app asks before configuring the SDK. Select **Animate text**, type up to 50 characters or choose **Use draft**, review the text and tap **Share with GIPHY & animate**. Copying a draft into this field does not submit it. The emoji, GIF and sticker tabs open native grids. GIF and sticker searches support creator queries such as `@username`. Selecting a result opens a preview with creator attribution when available. Only **Send to chat** uploads an attachment through the existing Matrix path. The draft remains in the composer. There is no Clips or audio mode.

Studio is independent of suggestions. If Studio is unavailable use the existing Search GIFs or Search stickers actions. Other platforms keep the existing picker. The pinned [Flutter plugin 2.0.1](https://pub.dev/packages/giphy_flutter_sdk/versions/2.0.1) uses Android UI SDK 2.5.4 and iOS SDK 2.4.0. The iOS build needs Xcode 26.4 or newer and iOS 15 for all pods, including libwebp.

### Privacy review before distribution

The [iOS](https://github.com/Giphy/giphy-ios-sdk/blob/2.4.0/Docs.md#data-collected-by-our-sdk) and [Android](https://github.com/Giphy/giphy-android-sdk/blob/main/Docs.md#data-collected-by-our-sdk) SDK disclosures list **Search History** and **Product Interaction** for analytics, product personalization and app functionality, marked unlinked and unused for tracking. Include these categories in the app privacy review and reconcile the archive privacy report with the store declarations before distribution. Also review user-submitted animation text as user content. GIPHY sees network addresses and may cache media on device. Trace supplies no Matrix identifiers to the SDK. Sharing with GIPHY happens outside Matrix encryption. Trace does not request advertising identifiers.

## Optional online GIF suggestions

[GIPHY requires a separate key per platform and section](https://developers.giphy.com/docs/api/). Automatic composer suggestions and manual search are different sections, even though both use Search. A shared key leaves automatic search disabled. Settings → Appearance shows **Online suggestions unavailable** when suggestions are enabled without a dedicated key. Opening a manual picker cancels pending automatic searches and returning does not resubmit the draft. The manual picker uses its own configuration and request path. A separate key protects its GIPHY key allowance but cannot prevent provider outages or broader provider restrictions.

### Enable an Android test build

1. In the [GIPHY developer dashboard](https://developers.giphy.com/dashboard/) choose Create an App → API. Request a free beta key specifically for Trace Android opt-in composer GIF suggestions. Describe automatic searches for the last eligible phrase after a pause, including short messages, direct thumbnail requests and explicit preview and send. Confirm that this usage and an independent quota are allowed before provisioning. Use beta keys only for testing. Obtain provider approval before production distribution.
2. Save the pair and run the check-only workflow above. Never reuse the manual key for suggestions.
3. In [Android Actions](https://github.com/khonager/Trace/actions/workflows/android.yml) run the workflow on `unstable`. Install the resulting signed Development APK. Go to Settings → Appearance → Suggest GIFs and stickers → Online GIF suggestions. Read the disclosure and opt in. In a synthetic test room type `Test` and pause. Clear the draft and try `Random` at least 15 seconds later. Try `Happy dancing cats!` and `Wie schön ist das?` with a pause between them. Choose **Suggest stickers instead of GIFs** to change the collection. Look for the Powered by GIPHY mark, tap a thumbnail and cancel the preview. Check that the text remains and nothing was sent. Disable online suggestions to hide the row.

### Data and limits

Only user edits in an active composer qualify. After 350 ms of quiet following whitespace or sentence punctuation, or 600 ms otherwise, Trace can send the last 50 characters of a message at whole-word boundaries to GIPHY, including a complete short message. Whitespace and punctuation are normalized. GIPHY sees the search and client IP even in encrypted rooms. Filters for credentials, links and identifiers cannot guarantee privacy. Previous one-word consent does not enable phrase sharing. Opt in again after updating. No room identifiers, history, analytics or user IDs are added.

Trace stores request timestamps and backoff deadlines, never a provider result cache. Searches are limited to 12 per installation per rolling hour, spaced at least 15 seconds apart. A change within that interval waits for the next available slot. Only the current phrase is eligible. Equivalent punctuation edits retain the visible row without a second request. A 429 pauses searches for at least an hour. The [beta allowance](https://developers.giphy.com/faq/) is shared across installations using the same key. A related row remains on screen during a refresh, including the wait for the next request slot. Empty, unrelated or sensitive drafts clear it immediately, as do sending, opting out and opening a manual picker. A failed, throttled or unrelated response hides the row. The built-in pack is available manually under **+ → Local stickers**. Online results use a dedicated, attributed row in provider order. Thumbnails and previews load directly and are discarded when dismissed or replaced. Sending explicitly uploads the selected GIF as a normal Matrix attachment.

See [API requirements](https://developers.giphy.com/docs/api/), [best practices](https://developers.giphy.com/docs/api/best-practices/) and [response codes](https://developers.giphy.com/docs/api/response-codes/). The [official attribution artwork](https://media.giphy.com/giphy-attribution-marks.zip) is bundled in assets/powered-by-giphy.png.
