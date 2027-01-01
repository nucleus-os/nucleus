# Text interaction architecture plan

Status: active. Phase 1 is in progress. The
[Chromium Find experiment](../platforms/web/web-platform-qualification.md#chromium-find)
qualified discovery separately from reveal and highlighting. Logical
range and geometry checks remain open.

## Invariant

A reader can select across paragraphs, copy the passage in reading order,
find another occurrence and return to the original selection. Reflow,
zoom and view recycling preserve the same logical passage. A search can
reach text outside the viewport without constructing a view for every
paragraph. Secure text never enters a search index, clipboard payload or
browser projection.

Follow the [application framework boundaries](application-framework-architecture.md)
and the [existing editing contract](ui/bitmeadow-ui-api-contract.md#text-editing-input-methods-and-pasteboard).
Keep this work in the existing owners until a consumer demonstrates a
missing boundary.

| Owner | Responsibility |
| --- | --- |
| Document or application | Stable content identity, revisions, reading order, text retrieval, permitted operations and edits |
| BitmeadowTextEditing | Directional UTF-16 selections, grapheme movement, composition and undo in each editor |
| Typography and text backend | Shaped lines, hit testing, caret positions and range rectangles |
| BitmeadowUI | Selection across views, command routing, search sessions, reveal, focus and semantic updates |
| Platform host | Input methods, clipboard transfers, native menus, assistive technology and browser integration |
| Renderer | Paint highlights, glyphs and carets from the same layout and transforms |

## Phase 1 — Prove browser Find and define logical ranges

Start with a disposable Chromium fixture on a local origin. Draw a short
document on a canvas with one visible match, one scrolled out of view,
one in an unmounted paragraph and one repeated across styled runs.
Include a second independent root and a secure field with a synthetic
sentinel. Use a normal profile with default graphics settings. The probe
needs no GPU-specific implementation.

Compare canvas alone, the accessible semantic projection and a candidate
projection of eligible document text in reading order. Test each separately.
Use the browser's actual Find bar through Ctrl+F or Command+F. Record the
match count, forward and reverse traversal, active highlight, scrolling,
focus on dismissal and behavior after resize, edits and root removal.
Check whether a match can reveal an unmounted paragraph and whether the
host can identify the active range using supported page APIs. A scripted
string search or an application shortcut cannot establish browser Find.

Reject a projection that duplicates matches or announcements, discloses
excluded content, misplaces highlights or requires an unbounded DOM.
Record discovery, reveal and highlight support separately. If Chromium
cannot provide all three, preserve the browser shortcut and expose a
distinct application Find command for complete document search. Revisit
on browser API or projection changes. Never infer the user's query from
scrolling or focus.

Use [TextSelection](../../frameworks/typography/Sources/BitmeadowTextEditing/TextEditorModel.swift)
inside an editor. Across content, identify each endpoint by document,
stable content identity and local UTF-16 offset. Preserve anchor and head
direction, plus caret affinity at ambiguous line boundaries. Associate
results with the source revision. Map through known edits or invalidate
before use. Never use a recycled view, glyph index or DOM node as an
enduring endpoint.

Resolve geometry from the same shaped layout used for drawing. Keep
multiple rectangles for bidirectional runs and wrapped lines. Apply
scroll, transforms, clipping and display scale once. Convert host offsets
at the adapter boundary and validate ranges before slicing text.

Gate on a recorded Chromium capability matrix and round trips from hit
to range to geometry for combining marks, emoji sequences, ligatures,
mixed Arabic and Latin, soft wraps and empty paragraphs. Require a
deterministic result after an endpoint is edited or removed.

## Phase 2 — Select across views

Give each reading region one selection owner. Ordinary labels outside a
reading region remain passive. Inside it, prose participates by default.
Skip decorative text and control captions. A link activates on a click
and participates in a drag selection. Nested reading regions and editable
controls own independent selections. Stop extension at their boundaries.
Keep selection, keyboard focus and assistive focus distinct.

Route extension, Select All and movement through the responder commands
and gesture arbitration in [desktop foundations](ui/bitmeadow-ui-desktop-foundations-plan.md).
Use the owning host's conventions for click counts, word and paragraph
selection, Shift extension, touch handles and context menus. Preserve
pointer capture during drag, autoscroll the nearest eligible viewport
and cancel on capture loss or detach. Give composition first use of keys.

Gate on forward and backward selection across wrapped, nested and
recycled content. Check that reflow preserves endpoints, dragging over a
link never activates it and selecting in one root leaves the other intact.

## Phase 3 — Transfer the selected passage

Serialize the logical range in reading order. Preserve explicit paragraph
breaks and exclude soft wraps. Join adjacent styled runs without adding
spaces. Offer plain text and, where supported, a sanitized rich
representation of the same content. Apply size limits before decoding
or allocating. Treat incoming markup as untrusted.

Use the context pasteboard and start activation-sensitive operations in
the originating event. Copy a snapshot. Cut only after a successful write
and revalidation of the original editable range. Reject stale paste or
cut completions after a selection change, edit, cancellation, adapter
replacement or detach. Group each accepted edit into one undo operation.

Gate on exact copied bytes across view boundaries, rich and plain
round trips, denied writes, late reads, secure entry and a real transfer
to and from another application.

## Phase 4 — Find, reveal and replace

Search a revisioned document snapshot in reading order, including eligible
content with no live view. Allow independent selection and search policy.
Match across adjacent runs. Define paragraph boundaries explicitly.
Use literal search by default and expose case sensitivity and whole-word
matching. Map normalized matches back to original source ranges. Test
canonical equivalents, case expansions and scripts without spaces.

Cancel superseded queries. Bound each work batch, yield to input and
discard stale results. Retain the active match separately from selection.
Navigate both ways, signal wraparound and expose result count and position
to assistive technology. Materialize the target, lay it out, reveal it
through nested scroll containers and correct the position after reflow.
Draw visible matches only. Dismissal restores prior focus when still valid.

Restrict replacement to editable content. Validate the revision and
nonoverlapping ranges before mutation. Apply Replace All as one undoable
transaction within one document. Defer conflicting edits during composition.

Gate on a reference search over the same text, rapid query changes, a
distant virtualized result, deletion during reveal and exact undo after
replacement changes the length of earlier matches.

## Phase 5 — Integrate platform interaction

Map the shared commands to platform menus, shortcuts and touch actions.
Preserve the window's input context, candidate geometry, marked range and
undo history. Publish range changes through the [accessibility tree](ui/accessibility-architecture.md).
Test native range conversions and actions on each supported host.

For [Web Phase 5](../platforms/web/bitmeadow-web-platform-plan.md#phase-5--run-a-complete-application),
carry forward the Phase 1 evidence. Exercise browser Find, application
Find, copy, selection and composition together in the canvas application.
Report each available capability separately. Use the real editing element
for the focused editor. Project a passage once and prevent duplicate
announcements or input delivery. Test native browser selection separately
from Find. Accept DOM selection changes only for a live root and mapped
range. Clear stale projections on navigation, reuse and detach.

Gate on real keyboard, pointer, touch, IME and assistive technology
sessions where supported. Verify that secure values, surrounding text
and selection details never cross the projection boundary. Record host
limitations and the conditions for retesting them.

## Phase 6 — Qualify scale and parity

Replay the same document, input sequence and expected source ranges on
Linux, macOS, Android, Windows and the Web as each host becomes available.
Compare selected text, match order, focus, undo and accessibility events.
Compare highlight pixels against each host's shaped geometry at fractional
scale, after font fallback and after zoom. Record unavailable hosts explicitly.

Increase document size at fixed viewport size and vary match density.
Measure first result, next result, input latency during search, peak index
and transfer bytes, live views, retained layouts, DOM nodes and redraw
area. Separate document storage from viewport resources. Set budgets from
the measured workloads. Require bounded live presentation state, prompt
cancellation and return to baseline after repeated teardown.

Close with repeatable qualification cases and measured limits in the
owning framework and platform documents. Preserve the policy for secure
content and the distinction between browser and application Find in the
published interaction contract.
