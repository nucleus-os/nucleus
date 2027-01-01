# Accessibility architecture

## Invariant

BitmeadowUI owns one platform-neutral accessibility tree with stable semantic
identity, immutable snapshots, incremental updates, typed actions, text/range
state, relationships, live regions, and virtualized children. Platform hosts
translate that tree into their native assistive-technology contract. Rendering
and compositor protocols are not accessibility databases.

Secure content is redacted before it reaches a platform bridge. Accessibility
actions return through the owning `UIContext` and main actor. A bridge never
retains a view as a transport object or grants a shell additional compositor
authority.

## Scene publication

`BitmeadowUI` publishes `AccessibilityTreeSnapshot` and
`AccessibilityTreeUpdate` from retained views and virtual elements. It supports
stable IDs, roles, traits, state, values, text selection, relationships,
announcements, focus, actions, and incremental subtree reuse. Each scene
publishes ordered window roots. An action belongs to its current attachment
and becomes invalid immediately on removal.

The first publication registers a weak reader with the UI context.
Ordinary mutations and bulk frame writes identify changed view owners.
Each tree marks their paths through its own ordered membership, independent
of visual publication. A branch holds its local children and the IDs it
contributes to its parent. Flattened groups can contribute several IDs.
Reconcile membership at the changed parent and retire unreachable branches
after visiting possible new parents. Propagate inherited movement through
descendants and reuse their local properties where exposure stays stable.

Resolve the affected records and their actions on the main actor before
committing the change. Sort only the output deltas. Full snapshot readers
share a stable value materialized on demand. Hosts can use ordered roots,
delta values and point lookups without constructing that dictionary.
Compare root order independently of node changes. An unchanged publication
preserves revision. An announcement alone advances it once.

Each scene keeps the newest 64 pending notifications. They expire on
window removal, hiding, a change of attachment or disconnect. A host can
consume a coalesced main-actor wake without requesting another frame.
Notifications posted during delivery remain pending for the next turn.
Keep only the final focus change per window between publications. A
round trip through a second field must leave the first field focused,
including when an announcement occurs between focus changes.

A virtualized collection's snapshot describes the items its viewport
materializes and the focused one, and states how many items there are.
Scrolling therefore costs what the viewport shows, whatever the collection
holds. Every item keeps its identity while it stays in the collection. The
tree describes any other item, and acts on it, when a bridge asks by identity
or position.

## Current Linux implementation

`LinuxAccessibility` implements the AT-SPI2 application boundary over
the accessibility bus. It owns:

- accessible, application, component, action, text, editable-text, value,
  selection, and relationship projections;
- exact D-Bus signature validation and typed error replies;
- incremental object publication and event encoding;
- every item of a virtualized collection, by child index or object path, with
  the manages-descendants state telling clients not to cache them. An item
  that scrolls in or out of view raises no children event;
- action dispatch into the BitmeadowUI tree;
- bounded disconnected-event buffering and reconnect registration;
- one reactor-integrated bus connection per UI host.

A Bitmeadow session owns its accessibility bus, as it owns its private session
bus. `nucomp session` runs a `dbus-daemon` with AT-SPI's own bus
configuration on `at-spi-bus` in the session's runtime directory, exports it as
`AT_SPI_BUS_ADDRESS`, and answers `org.a11y.Bus` and `org.a11y.Status` on the
session bus itself. The AT-SPI registry, which that bus activates, therefore
runs inside the session with its environment. `at-spi-bus-launcher` is never
activated: it prefers `dbus-broker`, which activates services as units of the
user's systemd manager, outside the session, where the registry finds the
login's own accessibility bus instead.

The service never waits for a bus on its host's loop. It registers only
after the bus has named the connection, so a bus that accepts a connection
and does not answer leaves the application running without accessibility.
Closing writes what is queued for at most a quarter second.

The native shell and the Linux application host each install one
`AtSPIBridge` and `AtSPIService`. The bridge combines scene roots in
attachment order, dispatches actions by semantic ID and removes a
scene's objects on detach, including the last root. The bridge keeps
ownership and root order. The service consumes changed nodes directly.
Materialize an existing scene on first attachment if it has already
published. Skip service work only when roots, nodes and notifications
are all unchanged. Export-model, wire-boundary, private-bus live, reconnect, malformed
request, announcement, action, and teardown tests define the Linux contract.

Linux publishes after processing a frame. The work shares the main thread
with input and the next frame callback. Measure it as part of the
[main turn](native-layout-qualification.md#linux-frame-wake-and-main-turn).
An empty registry event list still permits direct queries and D-Bus
signal subscriptions. Keep the exported state current and preserve
[delivery to those clients](../../architecture/system-architecture-qualification.md#accessibility-construction-follow-up).

## NitroUI mapping

NitroUI views' accessibility properties lower into the same BitmeadowUI semantic
model. Their roles, labels, hints, values, state, actions, relationships, live
regions, focus, and text semantics do not create a second accessibility tree.
Missing properties are added to the shared vocabulary only when they have a
stable platform-neutral meaning.

## Other platform bridges

UIKit begins publication on the first accessibility element request or
while VoiceOver is running. After a request, the surface keeps refreshing.
Keep the window as a container. A selectable window title covering the
surface can intercept exploration of every control. Update existing
elements by identity. Walk the ordered roots only on initial projection
or a change to roots, structure or exposure. A group gaining a label or
action can become exposed without a change to its children.

Resolve focus and speech against the resulting elements while the scene
is active. Tell VoiceOver about reading order changes with a
[layout notification](https://developer.apple.com/documentation/uikit/uiaccessibility/notification/layoutchanged).
Consume standalone speech on the scene wake. Discard it on a dormant or
detached surface. Only an element still in the current surface's index
can perform an action. VoiceOver exploration leaves keyboard focus alone.
An activated control outside an editor ends that edit if the action
leaves the same editor focused. Respect a new responder chosen by the
action. The [interaction checks](../../platforms/ios/ios-app-host-qualification.md#interaction-and-accessibility)
cover identity, order, property writes and action lifetime.

AppKit observes accessibility display settings. The [Mac host plan](../../platforms/macos/macos-metal-app-host-plan.md#phase-7--text-input-pasteboard-accessibility-and-menus)
owns the pending NSAccessibility projection of Bitmeadow controls.
Android accessibility nodes and actions remain future work.
The Windows host answers UI Automation from the published snapshot on any
thread. A list there offers the items the snapshot describes, each with its
position and the size of the set, and reaches the others by moving focus or
scrolling. Offering them through the ItemContainer and VirtualizedItem
patterns remains open. Each bridge is a separate
platform target with conformance fixtures; none changes the BitmeadowUI tree
contract to expose native object types.

The [browser host](../../platforms/web/bitmeadow-web-platform-plan.md#phase-5--run-a-complete-application)
projects the same deltas to semantic DOM nodes. Use point lookups for
list items and for rebuilding DOM order on root or structure changes.
Route actions through the owning UI context. Reconcile the editing element with the focused
semantic node so one control has one accessible identity. Verify focus,
selection, range conversion, action feedback and removal against the
browser tree and assistive technology. Keep secure text out of the DOM
projection and diagnostics.

## Product accessibility

The native shell and applications complete semantic labels, focus order,
keyboard navigation, reduced motion, increased contrast, reduced transparency,
and text scaling as ordinary product work. AT-SPI compatibility allows Orca and
other Linux assistive technologies to consume Bitmeadow applications.

[Desktop magnification](../../desktop/compositor/compositor-navigation-plan.md#phase-6--magnify-a-display)
belongs to compositor presentation and input mapping. It adds no
prerequisite to the platform bridge. A bundled screen reader, switch
control, voice control and live captions remain separate future products.
Live captions may consume a future PipeWire audio-capture
service after screen-recording work establishes that service; it does not share
a fictional plan phase or predeclared wire model.

## Verification contract

- Accessibility behavior is tested through snapshots, actions, and live native
  bridge fixtures rather than declaration-shape assertions.
- Virtualized collections expose bounded semantic children without
  materializing offscreen views.
- Secure text exports no recoverable value, selection, or surrounding text.
- Malformed peers receive scoped errors and cannot corrupt bridge state.
- Reconnect retains semantic identity without replaying stale removals or
  duplicate announcements.
- Host teardown removes every bus registration, callback, retained snapshot,
  and reactor source.
