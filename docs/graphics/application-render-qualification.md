# Application render qualification

An armed surface with eligible work can present while its UI actor is
busy. A stalled recorder or outstanding GPU use leaves protocol service
and input independent. Verify the [frame handoffs](../architecture/nucleus-runtime-architecture.md#application-frame-handoffs)
on the production routes. Use deterministic barriers and event order to
judge correctness. Keep physical pacing and latency evidence in
[render benchmarking](render-benchmarking.md#application-and-shell-traces).

## Fixture and observations

Use two independently configured surfaces. Give each a distinguishable
scene revision, buffer use and platform target. Start with a confirmed
presentation. Record the following at admission, delivery and retirement.

- Record the owner, thread, reactor turn, surface generation, input
  sequence, target, revision, submission and use identity. Assert ownership
  at creation, callback entry, use and final disposal.
- Record each channel's declared limits and high-water marks for items,
  logical and unique retained bytes, descriptors and reserved replies.
  Include running work and undelivered results. Fill each limit and
  attempt one more admission. Check the declared rejection, deferral or
  coalescing decision and continued control service.
- Compare each accepted obligation with its terminal outcome by identity.
  Separate presentation or discard, buffer release, GPU completion and
  producer notification. Equal aggregate counts can hide a duplicate
  and a missing result.

Inject work after the reactor has armed its wait and again while it
drains. The next eligible turn is the first turn whose readiness snapshot
includes that source with service credit available. Record why any turn
was ineligible. Require progress on that turn even without another wake.
Use a timeout only to abort a stuck fixture.

## Text replay

Run the UI text bridge tests on Linux and macOS. Compare exact pixels for
an override and an independently colored layout. Hold the borrow, drop the
last layout handle and reject a fresh lookup. Complete the held borrow.
With independent recording, query geometry on the UI actor while replaying
the same picture on the recorder. Compare geometry and pixels with an
unstalled control. Verify another registration can finish during replay.

## Linux connection and transactions

Run the standalone host and shell against a scripted peer. Keep a live
server independent of the deliberately held client actor. Also run
loopback tests with the server on its own main actor.

1. During discovery, arrange for the peer to need the same UI actor
   before answering. Verify dependent binds precede readiness. Cancel
   during a UI wait and disconnect before the first sync. Reject both
   startups. Cancellation alone leaves the connection usable.
2. Exercise buffered events, read cancellation, write backpressure and
   disconnect. Count registrations per display. For libwayland account for
   every prepared read with one completion or cancellation. Verify that a
   writable wake drains pending output and then removes writable interest.
3. Reenter from a callback, destroy its receiver and queue another event.
   Drop a receiver before descriptor and child-proxy delivery. Require
   no stale callback, leaked right, double destruction or nested commit.
4. Hold a configure decision for the first surface. Send a replacement
   configure and allow the second surface to commit. Inspect the peer's
   requests for applicable acknowledgement, role and surface state,
   synchronization, frame and feedback requests, attachment, damage and
   commit. Reject the obsolete decision without partial state. Check the
   synchronized child changes take effect with their parent.
5. Return feedback and release in both orders. Discard a presentation,
   replace the surface and deliver a late result for its previous use.
   Verify that only the old obligation settles.

## Independent stalls and recovery

Hold one barrier at a time. Confirm entry before injecting input and
issuing a display sync request on Linux. Observe service before releasing
the barrier. Inspect the wait dependencies for synchronous actor calls,
joins, GPU drains or locks held across delivery.

| Barrier | Required observation while held |
| --- | --- |
| UI actor before frame delivery | The connection services sync and admits input. An eligible retained scene advances to a new presentation without a new UI publication. UI callbacks remain pending. |
| Recording after revision selection | Input reaches the free UI actor and sync completes on the next eligible service turns. Publish successive revisions past the unclaimed capacity. |
| GPU retirement after submission | Keep the submitted use live. Exhaust free buffers without reuse or unbounded allocation. Input, sync and cancellation remain serviceable. |

Release each barrier. Verify the newest eligible revision appears with
accumulated damage. Match each admitted UI frame to one original target
and verify [frame order](../architecture/nucleus-runtime-architecture.md#presentation-clocks),
including input transitions around the frame boundary. Account for every
superseded revision and retired use. Repeat with close during delivery,
pause and resume, device loss and shutdown under capacity pressure.
Bring the host up again and confirm old callbacks cannot reach it.
After teardown require zero outstanding reservations and compare live
resources with the initial baseline.

## Platform adapters

On macOS follow the window across screens, resize it live, hide and
restore it, and detach during drawable delivery. Check the run-loop
owner, target identity, drawable completion and link invalidation.
On Android exercise the deterministic Vulkan scene, then repeat with
NitroUI when available. Verify the looper, preferred presentation and
deadline, one callback registration per armed clock, and window retention
across detach and replacement. Deliver an old callback after reattach.
Check [Android lifecycle and input](../platforms/android/android-render-stack-plan.md#phase-2--close-lifecycle-and-input)
on device. Package verification alone cannot establish device behavior.

## Evidence

Run `collider test --changed` on each owning host. Review omitted lanes
for runtime, GPU, thread sanitizer and Android coverage. Include client
and loopback suites and the generated binding check for dispatch changes.
Record the revision, host, exercised adapter, barrier, observed ordering,
capacity limits, peaks, outstanding uses and final outcomes. Keep raw
records under `.nucleus/`. Separate passing cases, failures and untested
hardware. Headless and virtual runs establish correctness only.

Linux and macOS UI suites established foreground pixel equality and
borrow lifetime. Linux client and loopback suites passed with dropped
descriptor delivery and registry destruction during dispatch. Socketpair
tests exercised flush recovery, abandoned sync observation and disconnect.
A same-actor peer completed discovery and dependent binds. Cancelling
startup left delivery available. The scripted registry and ping test
holds the UI actor from advertisement through three pong replies before
delivering the binding. The inbox test fills all three limits including
work in delivery. The client suite passed the `wayland-client` thread
sanitizer lane. Loopback passed with libwayland 1.24, 1.25 and 1.26.
A late text-input enter after surface destruction exposed a stale proxy
lookup during virtual display shutdown. The client now resolves object
arguments against live routes. A scripted late enter left the following
sync intact. The virtual DRM suite passed, including clean application
exit, and virtual session checks passed for shell startup and relaunch
with applications connected.

The [scripted peer](../../bindings/wayland/Tests/WaylandClientTests/WaylandClientTests.swift)
held one decision while another surface committed. A pong established
that a replacement configure reached the connection during encoding.
The old batch emitted nothing. The peer checked the next acknowledgement,
geometry, callback, feedback, synchronization points, attachment, damage
and commit, followed by a commit without a repeated acknowledgement.
Filling one surface's eight results left another surface able to commit.
The peer also checked child commit order, parent placement and stacking,
and detachment during submission. The [outcome tests](../../integration-tests/window-client-conformance/Tests/WindowClientInputIntegrationTests/SurfaceOutcomeTests.swift)
delivered feedback and release in either order across replacement.
Independent recording and platform presentation stalls remain open.
