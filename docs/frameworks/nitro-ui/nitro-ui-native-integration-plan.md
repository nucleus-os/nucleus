# NitroUI native integration plan

Status: active. Phase 1 passed the Swift ownership checks. Phase 2 is
next now that the [resize and frame cost work](../../README.md#native-ui)
is closed. Phases 1 through 3 land with [NitroUI platform](nitro-ui-platform-plan.md)
Phases 1 through 3 respectively. Phase 4 lands with platform Phase 4.
Phase 5 completes with [SDK](nitro-ui-sdk-plan.md) Phase 9.

## Invariant

Swift and React compose the same native BitmeadowUI controls. Each parent
owns one ordered set of children. Each connected layout root owns solver
state and applies frames for its participating views. An application can
use BitmeadowUI alone without linking Hermes, React or Nitro. Only the
host adapter knows how React reached a view.

Use the [upstream review baseline](nitro-ui-upstream-compatibility-plan.md)
to distinguish behavior that must match from implementation details that
Bitmeadow owns. Upstream's [host configuration](https://github.com/margelo/nitro-ui/blob/069a53a5bb62a13b3ad681419e7ad5a87550131a/packages/nitro-ui-renderer/src/NitroRendererHostConfig.ts)
changes native children and layout children separately. Its [Swift layout node](https://github.com/margelo/nitro-ui/blob/069a53a5bb62a13b3ad681419e7ad5a87550131a/packages/nitro-ui-renderer/Sources/NitroUIRenderer/LayoutNode.swift)
belongs to a hybrid object. BitmeadowUI must also support a view created,
moved and destroyed entirely from Swift.

Every phase that adds a binding follows the [boundary rules](../../architecture/bitmeadow-runtime-architecture.md#memory-safety-at-external-boundaries).
Inventory generated layout bindings, borrowed node identities, unretained
callback contexts, hybrid references, retained JavaScript functions and
external GPU leases. Test wrong-runtime access, generation reuse, callback
reentry, abandoned render, unmount during measurement and late results after
runtime shutdown. Exercise prompt and delayed garbage collection. Require
deterministic native cleanup, and wait for final GPU use independently of
collector timing. Repeat on generator and runtime upgrades.

Keep synchronous calls within the owning application. Multiple roots on
one main actor share its stalls. A registry limits construction in one
runtime. It grants no authority over another process. Keep view identities,
closures, raw pointers and GPU ownership local. Test
[root, runtime and process failure](nitro-ui-native-qualification.md#independent-lifetimes)
separately.

## Phase 1 — Establish native ownership

The [retained host](../../../frameworks/ui/Sources/BitmeadowUI/ViewLayout.swift)
passed the [ownership tests](../../../frameworks/ui/Tests/UITests/RetainedLayoutTests.swift)
with root-owned solver state. Repeat the [lifetime cases](../ui/native-layout-qualification.md#replay-and-attribution)
when binding the provider. Exercise mixed slots, reentrant edits and
destruction during measurement. Bind foreign
handles to checked view identities. Keep storage slots and indices
private to BitmeadowUI even when a view moves between roots.

One main-actor operation validates the parent, index, cycle freedom and root
ownership before changing native order. Reordering preserves identity.
Reparent by transferring membership once and invalidating both parents.
Detach ends membership and callbacks for that attachment. Keep the view
and its layout state alive until every active native callback returns.

Define explicit slots for foreign children. A React-managed list of
siblings and a Swift-managed list can meet at a slot. Neither edits the
other's order or private implementation children. Keep native measurement
and frame callbacks valid for the whole solve. Invalidate intrinsic size
on font, content, environment and constraint changes. Defer mutations
requested during a solve until it completes.

Gate with Swift-only fixtures for insert, reorder, detach, repeated
reattachment, failed moves, intrinsic size changes and owner destruction
during callbacks. Compare child order, frames, input targets and resource
balances through public behavior. Keep the existing native application
and shell working without a JavaScript runtime.

## Phase 2 — Bind the layout interface safely

Use Nitro for hybrid objects and services. Generate the layout foreign
function interface with the pinned [nitro-ffigen configuration](https://github.com/margelo/nitro-ui/blob/069a53a5bb62a13b3ad681419e7ad5a87550131a/packages/nitro-ui-layout/package.json).
Make its generator, headers, runtime bindings and host adapter a single
compatible set. Exercise development and release generation in
[native layout Phase 5](../ui/native-layout-plan.md). Keep the generated
interface on the NitroUI side of the boundary.

Upstream [resolves a numeric layout handle](https://github.com/margelo/nitro-ui/blob/069a53a5bb62a13b3ad681419e7ad5a87550131a/packages/nitro-ui-renderer/src/getViewLayoutNode.ts).
Expose an opaque identity with an exactly representable generation on
Bitmeadow. Resolve it inside the native adapter against the live owner,
runtime, attachment and actor before access. Never expose a dereferenceable
address or give JavaScript ownership of layout state. Apply the checks to
every generated entry point that accepts or returns a node. Scope native
access to the operation. Invalidate identities before reuse and retire
exhausted generations.

Gate on accepted live operations and controlled rejection after detach,
runtime replacement, wrong-owner access and attempted reuse. Exercise
measure and frame callbacks during cancellation under the applicable
[sanitizers](../../collider/ci-architecture.md#sanitizer-lanes). Verify that release
generation preserves the same checks.

## Phase 3 — Mount and retire native roots

A hybrid host instance retains the native view it presents and borrows
its layout identity. Adapt the renderer's structural operations to invoke
the Phase 1 mutation once. Remove the second provider mutation on this
host. Keep style updates and measurement on the same view. Distinguish
speculative instance creation from visible attachment. An abandoned
render must leave no registration, captured input or presentation work.

Keep [registerApp](https://github.com/margelo/nitro-ui/blob/069a53a5bb62a13b3ad681419e7ad5a87550131a/packages/nitro-ui-renderer/src/registerApp.ts)
for application-owned windows. Extend [renderRoot](https://github.com/margelo/nitro-ui/blob/069a53a5bb62a13b3ad681419e7ad5a87550131a/packages/nitro-ui-renderer/src/renderRoot.ts)
for embedding into an existing host. Return a disposable root registration
with update, error reporting and completion of unmount. The native owner
controls the window or surface independently of React.

1. Bind the container to a fresh root identity and one UI runtime. Subscribe
   to size and environment changes. Keep pending work scoped to that root.
2. Apply a React commit atomically to its managed children. Resolve dirty
   layout before publishing a scene. Merge repeated resize requests at a
   microtask checkpoint. Skip clean roots. An embedded subtree in an
   existing layout participates in its enclosing solve.
3. Give a detached portal or independently hosted cell its own constraints
   and solve only when it forms a distinct root. Preserve logical event
   ancestry, coordinate conversion and focus return across portal boundaries.
   Publish coherent frames after measurement, including intrinsic popups.
4. On close, stop new work, invalidate external entry points, unmount while
   internal cleanup still has valid access, remove listeners and gestures,
   cancel jobs and release resources. Drain callbacks before destroying the
   runtime. Repeated close is harmless. If the runtime fails, the native
   owner must finish cleanup without executing JavaScript. GPU retirement
   still waits for final native use.

Gate on Swift inside React, React inside Swift and both single-language
controls. Exercise two windows, independent roots on one runtime, portal
removal during resize, hidden content, suspended or abandoned renders,
Strict Mode remount and a failed root beside a healthy root. Closing one
must release its registrations and leave the other interactive.

## Phase 4 — Prove interaction and collection parity

Use the [desktop foundations](../ui/bitmeadow-ui-desktop-foundations-plan.md)
fixtures for keyboard traversal, gesture arbitration, input methods,
accessibility actions, animation interruption and focus restoration.
Verify mixed hierarchies at multiple scales. Check one semantic element
per control and one delivery per gesture or command.

Follow the [ListView snapshot contract](https://github.com/margelo/nitro-ui/blob/069a53a5bb62a13b3ad681419e7ad5a87550131a/packages/nitro-ui-renderer/src/specs/ListView.nitro.ts).
Keep item payloads in JavaScript. Give native code ordered IDs, types,
versions and estimated extents. Apply snapshots after commit, coalesce
pending work and settle each accepted request exactly once. Preserve the
visible anchor across inserts and size corrections. Reuse by compatible
type and reject callbacks from prior cell generations. Clear the data
source and release renderer closures before teardown.

Gate on a 10,000-item collection with bounded visible and prefetched cells,
rapid filtering, reordering, deleted focused rows, late image completion
and close during a pending snapshot. Compare with the Swift-only fixture.
Record mount counts, memory, scroll position and callback outcomes.
Repeat the [editable list and lifetime cases](nitro-ui-native-qualification.md)
in release mode before exporting the integration.

## Phase 5 — Qualify external embedding

Run the SDK sample on macOS and Linux with no checkout access. Repeat
the Phase 3 lifecycle matrix through the public interfaces, including
Fast Refresh in development, compiled release execution, paused callbacks,
runtime loss and pending frame leases. Record live native objects, handles,
listeners, JavaScript heap, retained GPU storage and high-water marks
after warm-up and repeated teardown. Require bounded steady state and
zero remaining root-owned registrations after settlement without forcing
collection for correctness.

Gate on an independently authored native view and an embedded React root
using only documented SDK capabilities. Transfer durable rules to the
[BitmeadowUI contract](../ui/bitmeadow-ui-api-contract.md) and SDK documentation.
Keep the cases in the upstream compatibility suite.
