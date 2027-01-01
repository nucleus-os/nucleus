# Bitmeadow desktop vision

## Invariant

A user can drag a window between displays, share one of them, start a game
on the other and keep working while the machine is busy. The pointer stays
connected to the hand. The window stays attached to the pointer. Text rests
on crisp pixels. Input goes where the user expects. Sharing respects the
user's choice, and locking the desktop protects it everywhere.

This is the experience Bitmeadow aims to deliver. The
[runtime architecture](../architecture/bitmeadow-runtime-architecture.md) describes what runs
today. The [execution order](../README.md#active-execution-plans) describes
how to close the gaps. A target here becomes a supported claim only with
evidence for the relevant applications, devices and workloads.

The [product strategy](bitmeadow-product-strategy.md) makes this desktop
the intended first flagship. The [launch plan](compositor-launch-plan.md)
uses evidence from everyday work to judge which configurations people can
rely on. The long-term quality bar applies independently of launch scope.

## Reference experiences

Use macOS to judge visual continuity, Windows to judge how much hardware
and application complexity the desktop absorbs, and dedicated gaming
compositors to judge the latency cost of presenting a frame. Carry forward
Linux's freedom to choose applications, peripherals, workflows and a shell.
Each comparison asks a specific question.

| Experience | Question to answer |
| --- | --- |
| Moving and resizing | Do content, chrome, clipping, shadows and input stay together through a reversal, a scale change and the last frame of motion? |
| Connecting a dock | Can the user keep working through display, keyboard, audio and network changes without repairing configuration or restarting applications? |
| Playing a game | How much time, variance, GPU work and power does the desktop add to an eligible fullscreen frame? What changes when an overlay appears? |
| Choosing a different workflow | Can a user change bindings, layout or shell while keeping the same application behavior, accessibility and protection of privileged operations? |

References guide the desired outcome. Platform APIs, visual identity and
implementation choices remain Bitmeadow's own. Windows compatibility here
means reliable use of supported Linux software and peripherals, including
applications running through Wine or Proton. It carries no promise of a
Windows driver or application ABI.

## A coherent image in motion and at rest

A window moves as a unit. Resize content and its frame together. When a
user grabs a window halfway through an animation, continue from what is
visible, preserving velocity where the interaction calls for it. Respect
reduced motion. A delayed client can keep showing its last usable content
without making unrelated windows wait.

Keep layout and hit testing in logical coordinates. Rasterize text and
paint at the backing scale, align shared edges once at rest and preserve
smooth motion between pixels. Cross an output boundary without a jump in
logical size, a misplaced popup or a drifting hotspot. Preserve color
intent across SDR and HDR displays. Check the captured image against the
promised capture color space and cursor mode.

Use consistent focus, dismissal, keyboard navigation and motion across
the [shell](../desktop/shell/shell-architecture.md), compositor and first-party applications.
Make every essential workflow usable with the keyboard and expose its
semantics through the [accessibility tree](../frameworks/ui/accessibility-architecture.md).
Keep secure text out of accessibility payloads, diagnostics and captures
according to its protection policy.

## Hardware that follows the user

Choose hardware paths by measured capability. Exercise internal panels,
external displays, docks, mixed scale and refresh, VRR, HDR, multiple GPUs
and separate render and display devices. Keep the remaining displays usable
when one is slow or disappears. Preserve the session with no connected
display and restore valid placement when a display returns.

Reconcile keyboards, high-rate mice, touchpads, touchscreens, tablets,
controllers, cameras and audio devices when they arrive, change or leave.
Keep permissions and device ownership with the appropriate platform service.
A lost device ends its gestures and grabs. Resume starts from current
device state, with stale callbacks unable to affect replacement devices.

Define the supported capability floor explicitly. If a required feature
is missing, identify the failing capability and affected operation. If
an optional feature is unavailable, preserve the remaining workflow and
make the limitation discoverable. Record tested combinations in
[hardware qualification](../desktop/compositor/compositor-hardware-qualification.md).

## Applications can stay independent

Ordinary applications work through standard Wayland, Xwayland, portals
and desktop services. A first-party toolkit must earn adoption through
quality. No application needs a private compositor connection to get
correct focus, frame pacing, scaling, clipboard or window behavior.

Exercise real workflows across GTK, Qt, browsers, Electron, creative tools,
SDL, Vulkan games, Steam and Proton, X11 applications and Flatpak. Test
copying text between toolkits, dragging a file into an editor, composing
text with an IME, sharing a window in a call and returning from fullscreen.
Check that permissions and selection ownership survive the intended
transitions. Publish the versions, protocols and limitations actually seen.

BitmeadowUI, NitroUI, the native shell and BitmeadowGPU should agree on
presentation time, scale, input ordering and the lifetime of shared images.
Give developers one explanation of when a frame may be drawn, when it was
shown and when a producer may reuse its storage. Preserve the independence
of client and compositor processes and the supported SDK boundary.

## Latency from the hand to the display

Aim for the earliest eligible presentation of each interaction. Measure
the whole path, including the application's response. Keep published
motion advancing while UI work is busy. Bound preparation, queue depth
and stale work per output. Preserve the order of clicks, keys, focus and
gestures when intermediate visual updates coalesce.

For an eligible fullscreen buffer, aim for [direct scanout](../desktop/compositor/direct-scanout.md)
with no compositor composition submission or avoidable copy. Show an
overlay, start capture, switch refresh policy and leave fullscreen without
a stale frame, lost input or premature buffer reuse. Charge any extra
capture work to the measured path. Apply the same latency discipline to
typing, scrolling, drawing and window movement.

Under contention, distinguish what can still run from what must wait for
a dependency. A slow client cannot monopolize interaction. A busy CRTC
cannot accept another flip until eligible. An unfinished GPU use retains
its buffer. Show the newest complete authorized state when service resumes
and account for every skipped frame.

## Memory safety at every boundary

A client can send an invalid request, change shared storage or disappear
while the GPU still uses its last frame. The desktop keeps running. Other
applications keep their data and input. Reject invalid work at the boundary
and retire every affected resource exactly once, after its last use.

Keep client-controlled data in checked Swift representations. Confine raw
memory access and foreign calls to small adapters with explicit bounds,
ownership and synchronization rules. Follow the [boundary rules](../architecture/bitmeadow-runtime-architecture.md#memory-safety-at-external-boundaries)
and repeat their [checks](../desktop/desktop-handoff-qualification.md#boundary-review)
whenever those rules change. Report what the compiler checks, what tests
exercise and what remains trusted. Language choice alone cannot establish
a safety advantage over another desktop.

## Reliability, privacy and control

Contain work at its source. Bound memory, descriptors, queued requests
and outstanding results. Preserve progress for independent work and
reserve capacity for revocation and shutdown. Keep the desktop usable
through service failure where recovery is possible. Explain the scope
of a restart when state or connections cannot survive it.

Lock covers every active display and any display that returns. Restore a
locked session securely after shell failure. Check authority again before
showing a frame or delivering a capture. Never spend privacy, correct
input routing or resource safety to improve a timing result.

Give users coherent defaults and control over output layout, scale,
input, bindings, motion, accessibility and shell preferences. Preserve
the [shell boundary](../desktop/compositor/shell-agnostic-compositor-architecture.md). Apply
[configuration](../desktop/compositor/compositor-configuration-system.md) through its owning
service, report rejected settings and preserve the last valid state.
A replacement shell receives only the capabilities it is authorized to use.

## Power and sustained performance

An unchanged desktop should sleep. Avoid polling, redundant animation
ticks and rendering hidden or unchanged content. Measure the cost of
waking for the first interaction as carefully as steady motion. Release
temporary performance boosts when their work ends.

Compare idle power, energy per completed task, battery discharge, sustained
frame times, thermal behavior and memory after repeated use. Include a
laptop on battery and a loaded desktop. A latency improvement that keeps
the GPU awake after interaction must account for the resulting battery
and thermal cost.

## How to decide between designs

1. State the user-visible problem and the workload that reproduces it.
   Identify the owner, affected applications and supported hardware.
2. Preserve memory safety, security, accessibility, protocol semantics
   and correct resource retirement. Reject any optimization that violates
   one of these requirements.
3. Compare the simplest viable designs at equivalent output quality. Check
   the slowest interactions, missed presentations, energy and recovery as
   well as typical throughput. Include the cost paid by other applications.
4. Add an executor, process, private mechanism or replacement library only
   for a demonstrated requirement. Name the benefit, ongoing compatibility
   obligation and evidence that would reverse the decision.
5. Turn the result into a repeatable regression case. Record the trade-off
   in the owning architecture and the evidence in
   [render benchmarking](../graphics/render-benchmarking.md#desktop-responsiveness).
   Qualify changes with both independent applications and the native stack.

Describe a lead only for a named scenario, measured configuration and
comparison set. Publish regressions, unsupported cases and uncertainty
alongside improvements. Recheck the claim when the relevant software,
hardware or workload changes.
