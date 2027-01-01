# Application navigation plan

Status: active. Phase 1 passed on the isolated Android emulator consumer.
Android SDK isolation passed on the emulator and Pixel. Phase 2 can
begin with the portable stack.

## Invariant

A screen is an identifiable destination inside a Bitmeadow window. Bitmeadow
owns the navigation history, retained content and transitions. The platform
owns the window, system gestures, application lifecycle and system UI.
Ordinary navigation keeps the window's rendering surface and presentation
clock. A push, pop or in-window sheet creates no activity, fragment, native
view controller, swapchain or render thread.

Use the existing [application ownership](application-framework-architecture.md)
and [view model](ui/ui-authoring-model.md). A stack is a BitmeadowUI container
that can be a window root or a child of another view. Applications can
continue to use a plain root. Start with Swift through `import Bitmeadow`.
Keep the implementation independent of NitroUI, the desktop shell and the
compositor's workspace navigation.

## Phase 1 — Preserve the host boundary

[Android SDK Phase 2](../distribution/android-sdk-and-samples-plan.md#phase-2--prove-an-isolated-android-sdk-build)
uses a single app-owned entry with no platform handles.
[WindowGroup](../../frameworks/application/Sources/BitmeadowApp/WindowGroup.swift)
materializes a root inside the window's rendering context. The host starts
the application once. A window normally owns one presentation surface.
Recreating that surface can replace the render generation while the window,
its root and application state survive. A new host gets independent state.

Keep route types, destination factories, titles and screen callbacks in
Swift. The platform delivers window-scoped events and receives the current
ability to handle back. Keep platform handles inside the adapter. Reserve
no public ABI for a future navigator. System permission prompts, document
pickers and authentication can use native presentation. A separately
requested window has its own scene lifetime.

**Gate passed.** An isolated application ran two live windows through one
generated entry on Android 17. An emulator check, since retired, observed
independent input and displayed colors. The selected subtree survived
rotation and a new surface generation under the same host. Closing the
other host retired its renderer and created a fresh root on replacement.
The generated C entry takes no arguments. Input stays on the owning
view and its native host. No navigation API crosses that boundary.

## Phase 2 — Own a portable stack

Use the [application API review](application-framework-architecture.md#public-surface-review)
to compare push, pop, replacement and callback order with UIKit navigation.
Test plain roots and the existing `ViewController` lifecycle separately.
A typed destination owns its occurrence in the path. Introducing another
controller hierarchy would require a demonstrated containment need.

After the isolated build, implement one typed Swift path and destination
lookup in BitmeadowUI. Give every occurrence its own stable identity, even
when two entries have equal route values. Build content on the main actor
in the window's context. Push, pop and replace the path atomically.
Resolve missing destinations before committing. Serialize reentrant requests
after the current change. Keep the root when popping an empty path.

Retain covered state, including scroll position, selection and the prior
focus target. Suspend covered input and accessibility actions. End pointer
capture and resolve text composition through the existing responder path.
Restore focus only if the target still belongs to the revealed subtree.
Expose optional Bitmeadow-drawn titles and back controls. Applications can
draw their own chrome or omit it entirely.

**Gate.** An external Swift consumer pushes the same route twice, edits
one instance and returns to the other. Verify identity, focus, text,
scroll, independent windows, failure and reentrant close in portable tests.
Document the public API and update the SDK skill with the first consumer.

## Phase 3 — Present interactive transitions

Compose outgoing and incoming subtrees in the same retained tree. Keep
one committed path and one reversible preview per navigation operation.
Begin captures the source, destination and operation identity. Progress
updates the visual preview. Cancellation restores the source. Commit
changes the path and transfers interaction once. Neither preview nor
animation completion repeats application lifecycle callbacks.

Use the [existing transaction outcomes](ui/bitmeadow-ui-api-contract.md#transactions-and-presentation-completion)
and [frame order](../architecture/bitmeadow-runtime-architecture.md#presentation-clocks).
Use retained transforms and opacity for autonomous motion. Coalesce
progress for the same operation while preserving begin and terminal events.
Release outgoing semantic ownership on removal and retain visual resources
through retirement. Respect reduced motion. Cancel a preview on resize,
surface loss or disconnect and reject late callbacks by identity.

**Gate.** Test commit, reversal, supersession, reduced motion, rejected
publication and teardown during delivery. Stall recording and GPU retirement
independently. Require bounded pending work, responsive input, exactly one
terminal outcome and unchanged surface and device identities during ordinary
navigation. Check the final visible subtree after recovery.

## Phase 4 — Integrate native back and dismissal

Route back to the eligible focused owner. Respect platform handling of
the IME and system UI first, then dismiss a transient presentation, then
offer the focused stack a pop. At the root relinquish back to the host.
Keep window close, application quit and history navigation distinct.

- Android binds predictive back start, progress, cancellation and invocation
  to one operation. Publish eligibility before the gesture. Support an
  invocation without a preview. Unregister on detach. Avoid a synchronous
  round trip to rendering or a second pop from key delivery.
- macOS, Linux and Windows use the window's command and responder path for
  keyboard, mouse and supported trackpad actions. Preserve editor shortcuts
  and native window management.
- Connect the [UIKit edge gesture](../platforms/ios/ios-app-host-qualification.md#interaction-and-accessibility)
  to the focused stack. Replace the fixture's preview owner and qualify
  system presentation, scene interruption and interactive dismissal.
  Its availability does not gate Android or desktop work.

**Gate.** On the emulator and an authorized physical Android device, verify
cancel and commit, keyboard dismissal, root fallback, rotation during
preview and stale callbacks after replacement. On each available desktop
host verify command routing, focus and independent windows. Record missing
physical gesture evidence separately.

## Phase 5 — Compose and restore navigation

Add in-window sheets, dialogs and overlays with explicit dismissal policy,
modal focus containment and accessibility isolation. Compose independent
paths with [desktop tabs and split views](ui/bitmeadow-ui-desktop-foundations-plan.md).
Preserve destination identity across compact and expanded layouts. Let
applications opt into shared-element transitions with stable element keys
and a fallback when a match is missing.

Map launch URLs, Android intents and subsequent activations to validated
route values. Restore committed entries and opt-in application state after
process recreation. Never persist views, native handles or a preview.
Define precedence for a new link over restored state and reject stale
system results after the requesting entry disappears.

**Gate.** Exercise a list, detail and editor in a standalone Swift app.
Check modal cancellation, adaptive layout, cold and warm deep links,
invalid restoration and process death mid-gesture. Verify that navigating
back returns to the expected entry and that unrelated windows retain
their own histories. Future authoring adapters must reuse this ownership.
