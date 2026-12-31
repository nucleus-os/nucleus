# Search and discovery for Web applications

Status: deferred until [Web Phase 6](bitmeadow-web-platform-plan.md#phase-6--deliver-the-web-sdk)
qualifies the external browser application. No change to SDK requirements
or the renderer is implied.

One URL should open a working application and describe it to someone who
cannot run it. Keep Swift, Wasm, WebGPU and the canvas in charge of the
interactive surface. The embedding site owns the public document, HTTP
responses and discovery policy. Test with an independent consumer and a
synthetic public color mixer. Keep site content out of the SDK.

## Phase 1 — Describe one public resource

Serve a stable HTTPS path with a useful HTML response before JS starts.
Use an explicit, reviewed public description of the mixer, its controls,
an example palette and a link to instructions. Give the page a unique
title, a concise description, one absolute canonical URL and a preview
image with alternative text. Use ordinary links with real destinations.
Serve the same content to humans, crawlers and link preview clients.

Keep a small, readable About panel in the document before and after
startup. It can use a native disclosure with its body already present.
Keep the title and purpose visible. Load the application directly without
an interstitial or a second implementation of the mixer. If execution
fails, retain the explanation, compatibility information and recovery
action. Do not require a click or successful GPU setup to fetch the text.

Google [does not index canvas pixels](https://developers.google.com/search/docs/fundamentals/get-started-developers).
The [accessible DOM projection](bitmeadow-web-platform-plan.md#phase-5--run-a-complete-application)
serves assistive technology and can include live edits. Never serialize it
into a public document. Exclude hidden keyword copies, crawler-specific
responses and text removed as soon as the renderer starts.

**Gate.** Fetch the deep link in a fresh profile and as plain HTML.
Inspect text, links and head fields without scripts. Check literal markup
characters in a public title and confirm a private test value appears in
no response, preview or published asset.

## Phase 2 — Embed the verified build

Require the [isolated Web deployment](bitmeadow-web-platform-plan.md#web-deployment)
on every application URL. Verify that a missing header leaves the same
readable public document and an actionable error without launching Wasm.
Use the [package instructions](../../../platforms/web/Package/README.md#deploy)
matching the qualified archive.
Generate the page with a trusted template and the matching verified loader
references. Preserve integrity checks, CSP, same-origin asset resolution,
MIME types and cache lifetimes at nested URLs. Keep user text out of
executable markup. Publish assets before switching HTML and retain the
previous set for open tabs. Measure the added HTML and preview bytes.
Keep metadata generation and preview capture off the startup path.

Opening About must preserve the active selection. Check keyboard access,
screen reader order and focus return across open, close and resize. Avoid
duplicate announcements between the document and the host. Browser Back,
Forward and refresh must reach the intended example. Missing documents
and missing binaries must return their own errors instead of a successful
application shell.

**Gate.** Run the [public document checks](web-platform-qualification.md#public-application-documents).
Compare the embedded and standalone builds with identical input, browser
and hardware. Record differences and publish only verified combinations.
Search ranking and indexing are external outcomes.
