# NitroUI desktop shell qualification

Status: active. Start after [native shell](native-shell-completion-plan.md)
Phase 6, [NitroUI platform](../../frameworks/nitro-ui/nitro-ui-platform-plan.md) Phase 10 and
[NitroUI SDK](../../frameworks/nitro-ui/nitro-ui-sdk-plan.md) Phase 9. This is an independent
consumer of those milestones. Compositor, SDK and engine work never
waits for the result.

## Invariant

Build the first-party shell primarily in React and TypeScript through
NitroUI. BitmeadowUI remains its native Swift UI framework throughout.
React owns product composition, navigation, ordinary interactions and
presentation state. Every NitroUI host view on Bitmeadow is backed by a
native BitmeadowUI view, just as the other NitroUI hosts use their platform
views. A React component can compose many views or none.

Use Swift directly for specialized BitmeadowUI views where native ownership
improves interaction, latency or clarity. Expose them through typed Nitro
properties, events and commands. A React launcher can compose a search
field, filters and results around a Swift-authored live preview. React
selects the item. The native preview owns frame delivery and retirement
without a React update for every frame. Keep a single owner for each
piece of state.

Follow the [NitroUI platform contract](../../frameworks/nitro-ui/nitro-ui-platform-plan.md#invariant)
and [native integration](../../frameworks/nitro-ui/nitro-ui-native-integration-plan.md). Swift
and React share one native hierarchy per connected root. Native controls
participate in the same input, focus, accessibility and rendering system.
A detached popup or independent surface can have its own layout root.

Use [shell architecture](shell-architecture.md) for the current Swift
implementation and the [compositor boundary](../compositor/shell-agnostic-compositor-architecture.md)
for authority. Qualify the change in how the shell is authored.
Keep one installed implementation. Evaluate candidates in isolated
qualification builds without runtime selection or fallback.

## Phase 1 — Establish independent baselines

Reuse the [application and shell traces](../../graphics/render-benchmarking.md#application-and-shell-traces)
from native shell qualification. Add Hermes pauses and React commits to
the same timeline. Keep cold pipeline preparation, GPU contention and
Wayland buffer waits distinguishable from runtime stalls.

Freeze the features qualified in native shell completion Phase 6. Compare
the candidate against that same set. Keep the [inventory](noctalia-parity-inventory.md)
rows awaiting this decision and [compositor navigation](../compositor/compositor-navigation-plan.md)
outside the comparison. Use the same compositor revision for both runs.

Reproduce the native shell's daily workflows with the intended release
toolchain. Save the revision, workload, data set, loaded libraries, hardware,
display configuration and power policy. Capture cold start to first
interactive panel, input to visible response, missed frames, idle wakeups,
CPU, energy, peak and steady proportional memory, retained resources after
repeated surface churn and time to recover after failure. Include the
whole session and each process so splitting a process cannot hide cost.

Use [desktop responsiveness](../../graphics/render-benchmarking.md#desktop-responsiveness)
and the [comparison protocol](../desktop-competitive-benchmarking-plan.md).
Before candidate runs, record numeric acceptance bounds for each workload
from existing budgets and repeated baseline variation. Define tail metrics,
sample sizes and the acceptable difference for each measurement. Keep the
same output quality, caches, accessibility settings and display modes.
Inconclusive measurements require more evidence.

Exercise independent clients with no shell, then a conformant third-party
shell and then the installed shell. Verify focus, workspace actions,
presentation and capture policy without importing shell code into the
compositor. Record the capabilities each shell actually implements.

Gate on repeatable baselines, a frozen comparison protocol and independent
compositor progress through shell exit and replacement.

## Phase 2 — Keep authority outside the UI runtime

Keep the Swift surface registry, Wayland roles, buffers, input translation,
accessibility bridge and service projections. Expose bounded typed state
and validated intents through Nitro. Coalesce replaceable state, preserve
ordered actions, reject stale surface generations and release outstanding
leases on teardown. Rebuild from authoritative state after reconnection.
Keep handles, credentials, unrestricted IPC and privileged clients outside
JavaScript. Validate authority at the receiving service or compositor.

React commits on the shell main actor. Start with one shared UI runtime
per shell process. Mount disposable roots into Swift-owned panel, dock,
launcher and notification containers. Share typed state and isolate root
subscriptions. Distinguish local component errors from runtime loss.
Recreate only affected roots on output changes and all roots on runtime
replacement. A blocked callback can stall the entire UI process. Keep lock acquisition, secure input, authentication UI,
session recovery and revocation operable in trusted native owners outside
that failure domain. The compositor owns lock enforcement. Preserve secure
coverage on every output during runtime loss, restart and hotplug. Never
require a JavaScript callback to complete unlock or authorize capture.
Isolate ordinary shell views from credential memory and trusted surfaces.

Gate on deliberately stalled and terminated UI processes during lock,
authentication, sharing, hotplug and shutdown. Verify unrelated client
progress, bounded resource use, no exposure or stale grants, successful
native recovery and no dependency on the stalled actor. Repeat the
[memory safety checks](../desktop-handoff-qualification.md#boundary-review) for new
callbacks, object lifetimes and teardown paths.

## Phase 3 — Exercise the shared application stack

Drive panel motion and material strength from one native progress value.
Exercise notification displacement, a virtualized launcher with sticky
content, dock hover geometry and a slider with delayed, rejected and
reordered replies. React owns the requested product state. Native controls
own granted visual movement. Services own accepted values. Verify that
an older reply cannot rewind a newer interaction.

Stall React during admitted motion and again before gesture arbitration.
Verify only authorized movement continues, new decisions wait, and removal
or runtime replacement revokes grants without duplicate callbacks. Compare
the displayed geometry, accessibility bounds and actual sampled sequence.
Change content behind a translucent panel with the shell idle. Require
correct compositor updates without a React commit or access to client pixels.

Build a representative panel, launcher and settings interaction in an
isolated candidate using the SDK bundler and release runtime. Use React
for composition and state transitions. Keep frame-critical animation,
drawing and input mechanisms native. Measure long callbacks, collection
pauses, event backlog and presentation separately. Never require a React
commit for each animation frame. Include bursty notifications, search,
keyboard navigation, assistive technology and fractional scaling.

Use public framework APIs for reusable capabilities. Prove each addition
with an independent application. Keep desktop authority in shell-specific
adapters. Package only the reviewed first-party bundle. Exclude development
servers, remote code loading, arbitrary extensions and production inspector
access. No browser is required.

Gate on equivalent semantics and the Phase 1 bounds. Exercise a Swift
view composed through NitroUI beside React-authored controls. Verify
layout under scale changes, focus traversal, accessibility order, gesture
delivery and disposal during removal and remount. Reproduce failures in
a Swift-only BitmeadowUI fixture and through NitroUI to locate the defect.

Extend React orchestration to notifications, quick settings, workspace
presentation and output-specific surfaces. Keep specialized Swift views
where they best serve the interaction.
Repeat every supported native workflow against the complete candidate.

## Phase 4 — Decide and converge

Run a multi-week unattended session with periodic mount, unmount,
notification, hotplug, lock, runtime restart and idle cycles. Include
an uninterrupted interval without restarts to expose gradual retention.
Record the duration, cycle counts, callback backlog, live roots, native
allocations, GPU leases, heap and resident memory after each steady-state
recovery. Compare against the Phase 1 limits and equivalent Swift workload.
Reject sustained unexplained growth or registrations surviving teardown.
Keep shorter deterministic churn cases in regular verification.

Publish matched results for every workload and configuration, including
regressions, uncertainty and the operational cost of the runtime. Require
feature and accessibility parity, all security and recovery checks, all
predeclared performance bounds and demonstrated reuse in an independent
application. A gain in one workload cannot excuse a failed requirement.

On success, retire superseded Swift orchestration and duplicate views.
Keep BitmeadowUI, specialized Swift components, trusted native UI and host
mechanisms. Remove the qualification-only assembly. On failure, retain
the current Swift-authored shell, remove the candidate and record the failed requirement
and evidence needed to reopen it. Keep reusable behavioral tests.

Either outcome starts the plans that waited to be authored once: the
[settings application](shell-settings-application-plan.md),
[extensions](shell-extensions-plan.md),
[desktop widgets](shell-desktop-widgets-plan.md), Phase 5 of
[bar and widgets](shell-bar-and-widgets-plan.md) and Phase 2 of
[capture tools](shell-capture-tools-plan.md).

Gate on a single installed first-party shell, a clean compositor-only
dependency closure, independent shell replacement and a repeat of installed
session qualification. Update the runtime, shell, session, packaging and
SDK documents with the actual decision. Engine and application consumers
remain independent of the shell either way.
