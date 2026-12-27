# Optional online GIF suggestions

Android builds without a dedicated key offer offline suggestions only. The manual picker uses its own configuration and request path. A separate key protects its GIPHY key allowance but cannot prevent provider outages or broader provider restrictions.

## Enable an Android test build

1. In the [GIPHY developer dashboard](https://developers.giphy.com/dashboard/) choose Create an App → API. Request a free beta key specifically for Trace Android opt-in composer GIF suggestions. Describe automatic searches for the last eligible typed word after a pause, including single-word drafts, direct thumbnail requests and explicit preview and send. Confirm that this usage and an independent quota are allowed before provisioning. Use beta keys only for testing. Obtain provider approval before production distribution.
2. In [Trace Actions secrets](https://github.com/khonager/Trace/settings/secrets/actions) create the repository secret `TRACE_GIPHY_SUGGESTIONS_ANDROID_KEY`. Never use the manual `TRACE_GIPHY_API_KEY` or a key assigned to another platform. Missing and identical keys disable this integration. The key stays out of Git but is recoverable from distributed client binaries. Use only a client key intended for this purpose.
3. In [Android Actions](https://github.com/khonager/Trace/actions/workflows/android.yml) run the workflow on `unstable`. Install the resulting signed Development APK. Go to Settings → Appearance → Suggest GIFs and stickers → Online GIF suggestions. Read the disclosure and opt in. In a synthetic test room type `Test` and pause. Clear the draft and try `Random` at least 15 seconds later. Look for the Powered by GIPHY mark, tap a thumbnail and cancel the preview. Check that the text remains and nothing was sent. Disable online suggestions to return to local results.

## Data and limits

Only user edits in an active composer qualify. After 900 ms without edits, one word of 3–18 letters (the lowercase last word of a short phrase or a single lowercase or initially capitalized word) may go directly to GIPHY with the client IP, even in an encrypted chat. Private-looking patterns are skipped. A word can still be sensitive. For a one-word draft, the search term is the entire draft. Earlier consent for multi-word drafts does not enable this behavior. Users must opt in again. No room identifiers, history, analytics or user IDs are added.

Trace stores request timestamps and backoff deadlines, never a provider result cache. Searches are limited to 12 per installation per rolling hour, spaced at least 15 seconds apart. A 429 pauses searches for at least an hour. The [beta allowance](https://developers.giphy.com/faq/) is shared across installations using the same key. Offline suggestions fill gaps. Online results use a dedicated, attributed row in provider order. Thumbnails and previews load directly and are discarded when dismissed or replaced. Sending explicitly uploads the selected GIF as a normal Matrix attachment.

See [API requirements](https://developers.giphy.com/docs/api/), [best practices](https://developers.giphy.com/docs/api/best-practices/) and [response codes](https://developers.giphy.com/docs/api/response-codes/). The [official attribution artwork](https://media.giphy.com/giphy-attribution-marks.zip) is bundled in assets/powered-by-giphy.png.
