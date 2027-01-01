# Incremental accessibility publication

Status: active. Linux qualification passed. Phase 6 is next.

A single label edit should change one semantic record even when the
window contains thousands of siblings. A client arriving after that edit
must immediately read the current label. Preserve the [accessibility
contract](bitmeadow-ui-api-contract.md#accessibility-publication) and the
[platform boundaries](accessibility-architecture.md).

## Phase 1 — Separate construction, projection and delivery

Complete. The [retained benchmarks and private bus](../../architecture/system-architecture-qualification.md#accessibility-construction-follow-up)
isolated the shared cost on Linux and both Macs. With 1,920 labels,
changing one took 2.156 ms in the Linux tree and changing 120 took
2.259 ms. Both visited 1,922 entries. A clean publication still took
1.100 ms. The [UIKit fixture](../../platforms/ios/ios-app-host-qualification.md#interaction-and-accessibility)
found a separate full projection after either an edit or an announcement.
No Mac application presently pays for an AppKit projection.

## Phase 2 — Separate unchanged state from notifications

Complete. Linux run `20270101T031437.726Z-219768361` measured 0.0025 ms
clean and 0.0030 ms announcement-only for 1,920 labels with zero node
copies, comparisons, merges or sorted IDs. Run `20270101T031437.288Z-3051902756`
checked window-only edits, reorder, bounded storage and delivery during a
wake. Each scene keeps up to 64 pending notifications and drops expired
attachments. Linux consumes the wake directly. UIKit connects in Phase 6.

Give each scene a publication boundary independent of drawing. Check
ordered visible windows, identity and attachment of their roots, title,
role, key and modal state, frame, display exclusions and semantic subtree
generations. Include pending geometry before deciding that a root is
clean. Reuse its published state across clean turns. Compare root order
explicitly. `AccessibilityTreeUpdate.isEmpty` alone misses a reorder.

Drain explicit notifications once per owning context. Deliver an
announcement without a node change or new rendered frame. Arrange a
coalesced host wake for pending work and define when notifications expire
on hiding, disconnect and replacement. Bound pending storage even on a
host that never requests a tree. A first query needs current state and
must never replay speech from a discarded surface.

**Gate.** Count entries merged, sorted, compared and copied in addition to
view visits. A warm clean pass at both fixture sizes does none of those
operations on descendants and preserves revision. An announcement advances
revision once, delivers once and changes zero nodes. Exercise a window-only
change, focus, reorder, a notification during delivery and a dormant host.

## Phase 3 — Update the affected semantic records

Complete. The [retained checks](../../architecture/system-architecture-qualification.md#accessibility-construction-follow-up)
now require one copy and comparison for one label. The fresh traversal
matched across reparenting, explicit order, hiding and action replacement.
All 64 temporary views and their records retired. Studio and Linux passed
the shared accessibility tests. The held snapshot models a concurrent
reader. Actual Windows provider verification belongs to Phase 6.

Own one record per live semantic ID in the scene, with ordered children,
its current parent and attachment, and a route to the owning context.
Keep handlers and collection lookups on the main actor. Replace cached
copies of whole descendant dictionaries with local membership and the
information needed to reach affected owners through flattened groups.

1. Record affected owners at mutation time. Coalesce by identity and
   attachment. Visual publication can consume its dirty children before
   accessibility runs, so each consumer needs its own progress. Capture
   the pending set at publication and keep new invalidations for the next
   pass. Charge this bookkeeping to mutation as well as publication.
2. Resolve a value or selection edit locally. Compare old and new records
   at most once per candidate. Sort only changed IDs for deterministic
   deltas. Refresh a replaced action even when its exported fields match.
3. Reconcile order and membership at the affected parent for insertion,
   removal, reparenting, visibility, explicit accessibility children and
   virtual providers. Invalidate both focus endpoints. Retire obsolete
   records, handlers and collection routes once ownership is settled.
   Preserve viewport and focused items plus on-demand offscreen lookup.
4. Propagate actual geometry changes through affected descendants,
   including bulk moves, transforms, scrolling and exclusions. Preserve
   every required bounds event. Initial publication and wholesale
   replacement can traverse the whole tree.

Keep the public snapshot a stable value. Let adapters consume the delta,
ordered roots and point lookups without requesting a fresh flat dictionary.
Materialize a full snapshot for readers that require it. Measure copies
with an old snapshot held across mutations, including a Windows reader.
Choose more complex storage only if those reads justify it.

**Gate.** Compare snapshots, ordered changes, notifications and action
results with a fresh traversal through mixed edit sequences. Test before
and after visual publication. One label edit visits no clean siblings
and copies no full table at either size. Test secure editing, replacement
and stale actions. After 64 add/remove cycles the live cache returns to
baseline. Disconnect leaves no routes and delivers the final removals.

## Phase 4 — Apply only the required Linux export changes

Complete. Run `20270101T032604.387Z-2767556251` passed late and direct
client access, zero and one registry subscription, standalone speech,
root order, reconnect and final detach. Unchanged turns skip the service.
Run `20270101T032604.661Z-567602725` measured 0.330 ms to project 120
changes. Phase 5 uses the new bridge, projection and delivery markers
on the physical session.

Combine deltas in scene attachment order. Handle first attachment of an
already published scene, root-only changes and final detach explicitly.
Skip service work on a truly unchanged export. Preserve announcement-only
delivery, queryable state, registration, reconnect and required signals.
An empty AT-SPI listener registry cannot identify all clients.

**Gate.** Check the shell and application host. On a private bus, query
the latest value before subscribing, observe changes with a direct match
rule, exercise actions, focus, virtual children and reconnection, then
remove the last scene. Repeat with registered listeners. Record merge,
projection and emission separately. Keep the service responsive while
idle and the disconnected queue bounded.

## Phase 5 — Recheck the main turn and frame delivery

Complete. [Linux physical measurements](native-layout-qualification.md#incremental-accessibility-on-the-linux-display)
showed 3.40 ms of main-thread CPU per step against 6.09 previously.
Three callbacks overlapped export. The direct wake experiment gave no
clear improvement. All controls passed. Keep occasional two-period
table gaps open in the resize review.

Repeat the retained and live controls, then the [physical Linux trace](native-layout-qualification.md#linux-frame-wake-and-main-turn)
with listener state recorded. Include the changing table, isolated edits,
scrolling, ancestor motion and an unchanged scene. Compare mutation cost,
main-turn median and p99, waits into the next turn, CPU work, memory,
signal counts and visible gaps. Keep pacing and render wake routing fixed.

**Gate.** Establish whether the next callback still waits for publication.
Report missed refreshes separately from CPU savings. Evaluate a direct
render wake independently after measuring the remaining wait. Return
the Linux evidence to the [resize review](../../graphics/native-resize-plan.md#phase-5--qualify-motion-and-review-the-baseline).
Studio render and presentation work remains independent.

## Phase 6 — Patch native elements without rebuilding their order

In UIKit keep first-query and VoiceOver activation. Update existing
elements by ID. Reconcile reading order when exposure, structure or
ordering changes, including a group gaining a label or action. Deliver
focus and speech against the resulting live elements. Keep detached
elements inert. Verify the same shared deltas with the browser and the
immutable snapshot with UI Automation. The [Mac host plan](../../platforms/macos/macos-metal-app-host-plan.md#phase-7--text-input-pasteboard-accessibility-and-menus)
owns the first AppKit projection.

**Gate.** On phone and tablet Simulator, count one element write for
a label edit and zero for a pure announcement. Preserve identities,
reading order, bounds and secure values through focus, reorder, rotation
and surface replacement. Verify reading order, speech and actions with
VoiceOver on a phone. Record device evidence separately.
