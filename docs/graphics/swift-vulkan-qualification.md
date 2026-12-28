# Swift Vulkan qualification

## Invariant

The vendored headers define the ABI. The pinned registry describes the
API. Independent probes establish what the generated Swift actually calls.
Keep generator correctness, encoding cost and renderer performance as
separate results. Repeat the affected checks for each registry, header,
toolchain, target or binding change.

## Linux direct presentation

Run a continuously drawing Wayland client with validation on the selected
DRM device. Check the advertised synchronization protocol and negotiated
format modifier. Exercise resize and close with frames outstanding. Check
the application log, validation output and kernel log together. Repeat the
host's release-order and hidden-window tests with explicit synchronization.
Use presentation timestamps for cadence. Sample live allocations after
warmup at a fixed size, separating driver memory from host allocations.

An RTX 4090 development run forced a linear render target with a shader
requiring disabled draw parameters. It lost the device with
[NVIDIA Xid 69](https://docs.nvidia.com/deploy/xid-errors/latest/analyzing-xid-catalog.html).
The class error alone does not identify the cause. The device now checks
and enables shader draw parameters and negotiates layouts with the receiver.
Subsequent runs used tiled images. Linear-only operation remains unverified.
On recurrence, preserve the validation messages, shader capabilities,
driver version, modifier and first failed Vulkan call before isolating
each variable on a dedicated device.

## Registry and ABI

Pair the registry, version marker and complete header tree from one
revision. Reject skew before regeneration. Use small independent registry
fixtures with known values and availability. Include negative extension
offsets, high 64-bit flags, aliases and promotions, conditional commands,
platform guards and declarations outside the selected API. Inject unknown
expressions, alias cycles, dangling references and conflicting Swift
spellings. Verify the specific diagnostic and absence of partial output.

Compile independent C probes against the pinned headers on each target.
Compare sizes, alignment, offsets where addressable, handle representation,
structure tags and bit patterns with imported values. Exercise unions,
fixed arrays, callbacks and function pointers through C round trips.
Check that an Android-only command can be called on Android without
requiring its platform types on Linux. Distinguish cross-compilation
evidence from execution on a device.

The system Phase 6 baseline generated 576,473 bytes. Filtering Vulkan SC
and emitting the Android guard and independent alias loader names yielded
604,121 bytes. Regeneration on macOS reproduced that output after a
fixture-only diagnostic change. The pinned registry aliases two surface
capability tags that differ only by an underscore. They intentionally
share a Swift member. A collision between independent values fails.

Linux VulkanTests compared the application info layout, image handle,
structure tag and 64-bit mask with C and exercised the union array and
callback. The Android project cross-compiled the platform dispatch and
linked the host, including the call through `vkCreateAndroidSurfaceKHR`
with the imported `VkAndroidSurfaceCreateInfoKHR`. The C round trip ran
on Linux only. Structures, unions
and function pointer types still use the C importer for ABI fidelity.

## Generation and build cost

Use [Collider generation](../collider/collider-architecture.md#generated-sources).
`collider generate vulkan` runs on Linux and on a Mac. Reproduce the
committed tree on each from a clean output. Check removal as well as
addition of declarations. Exercise the generated-source check with stale
output. Keep generated declarations free of host paths and timestamps.

Compare planned and actual work against the
[invalidation fixtures](../collider/collider-build-qualification.md#invalidation-matrix).
Measure generator time, output bytes, Swift frontend and module emission
cost, peak memory, link time, artifact size and downstream retests.
Compare a generator edit with identical output, one changed declaration,
a header-only change and an unrelated renderer edit. Revalidate the
matched inputs on a header change. Identical outputs preserve consumers
whose other inputs are unchanged. Keep independent Metal work reusable.
Split generated sources only for measured benefit. Update the catalog's
output roots, regeneration, stale-file removal and checks together.

## Dispatch and borrowing

The first Phase 3 migration generated 668,336 bytes. The macOS
`vulkan.generated-check` matched the committed Swift source. Linux
`VulkanTests` exercised distinct device functions, repeated names,
disabled commands, an instance alias, missing commands and cleanup.
The C probe checked a writable feature chain and returned a timeline
semaphore bit. Swift checked detachment on a thrown error. Enumeration
covered incomplete count and fill calls, growth, shrinkage, an empty
result, an overreported count and an unknown driver error.
`RendererVulkanTests` exercised optional presentation timing selection.

The completed migration generated 686,708 bytes. The macOS role checked
the result byte for byte. A recording loader exercised the production
device creation path with headless, DMA-BUF and Android swapchain
contracts. It observed the enabled extensions, feature tags, one lookup
per command and one device destruction, including when a missing
required or timing command prevented queue acquisition. Independent C
probes read timed presentation inputs and wrote surface capabilities.
The Linux tests checked that thrown errors detach both chains and that
short modifier lists and paired time domains return only written values.

Linux run `20261219T082048.614Z-311732213` passed 17 binding, 22 renderer,
two loader, 34 headless, 17 DRM compositor and 44 Linux window tests.
The four borrow tests passed under both sanitizers and the six DMA-BUF
failure tests passed under undefined-behavior sanitization. The RTX 4090
run used a virtual display. The validation layer caught a missing
`VkSemaphoreGetFdInfoKHR` tag during migration. After correction, only
the deliberate null-count control reported a validation error. The SDK
consumer built and ran its GPU, foundation and desktop clients.

Repeat with Collider on Linux using `test.VulkanTests.linux-x86_64`,
`test.RendererVulkanTests.linux-x86_64`, the GPU loader, headless and
DRM lanes, `sanitize.address.vulkan-borrows.linux-x86_64`,
`sanitize.undefined.vulkan-borrows.linux-x86_64` and
`sanitize.undefined.core-boundaries.linux-x86_64`. From `collider/`,
run `collider --go-tool test -count=1 -run '^TestVulkanBorrowDiagnostics$' ./internal/framework`.
The valid client compiled. The compiler rejected mixed image and buffer
kinds, an owner copy, an escaping borrow, a wrong root and a duplicate
member. The Android host linked the generated calls. The
[physical validation lane](../platforms/android/android-swift-java-qualification.md#vulkan-validation-on-the-phone)
checked acquisition, untimed present and replacement on a Pixel 7 Pro.
The swapchain's presentation-stage clock was unavailable for physical
device calibration. Repeat timed present on a device with a usable
absolute presentation clock.

Every platform uses a Vulkan 1.3 minimum. Loader and device checks
apply separately. The Android 17.2 x86_64 guest exposed a 1.4 loader,
a 1.3 Gfxstream device, the required extensions and all three feature
bits. The arm64 smoke app submitted before and after pause and process
recreation. No desktop driver that stops at 1.3 has run the renderer:
the Linux and Proton lanes run on one that reports 1.4. The Windows
[surface probe](../../collider/internal/fixture/testdata/windows/README.md#execution-evidence)
requires 1.3. Repeat on a 1.3 desktop driver, such as Intel's for its
8th to 10th generation graphics.

Use fake instance and device loaders that record the requested name,
parent and call count. Supply distinct addresses for distinct devices.
Vary API versions, enabled extensions, feature bits and missing symbols
independently. Exercise core promotion, extension aliases, optional groups
and a returned address for a disabled capability. Require a precise failure
before first use, cleanup on partial creation and zero lookups in recording.

Pass structures to an independent C sink that walks the chain, verifies
tags, order, alignment, termination and counts, then populates writable
outputs. Cover empty spans, parallel arrays, nested chains, overflow,
invalid roots, prohibited duplicates and early exits. Exercise enumeration
growth, shrinkage, `VK_INCOMPLETE`, hard failures, timeout and unknown
result values. Keep driver-owned and callback-retained pointers out of
scoped outputs. Use compile-failure fixtures for escaping a scoped borrow,
mixing handle kinds and copying an owner. Check the corresponding valid
calls in the same target configuration. Exercise address and undefined
behavior checks separately from optimized measurements.

## Ownership and retirement

Test destruction with a counting dispatch and a controlled completion
source. Inject failure after each successful acquisition, including a
partially created batch. Exercise owner transfer, parent release first,
pool reset, imported descriptor failure, abandoned recording, rejected
submission, old-device completion after replacement and device loss.
Require no destruction of borrowed handles, leaks or duplicate releases.

Use the existing renderer and host fixtures with validation enabled.
Hold render completion, copy completion, client release and scanout
retirement independently. Verify that reuse waits for all relevant uses
and unrelated targets progress. Include headless validation, the Linux
copy into a virtual display and Android swapchain replacement where
applicable.
Repeat owner movement and shutdown under thread sanitization.

For Android and Windows run the [application owner checks](application-render-qualification.md#platform-adapters).
Both hosts render in window coordinates. Require identity pre-transform
support so the presentation engine applies the display rotation. A surface
reporting a rotated current transform still receives upright content.
On Android check the position of a known row after rotating and changing
density. Matching swapchain and window extents alone can hide a sideways
image.
Keep acquisition, submission and presentation records separate. In
`replacementKeepsOldPresentEvidenceSeparate` retire the old submission
while its presentation remains pending. Complete that presentation while
the replacement owns its own acquisition and submission. Require the
replacement's obligations to survive and both devices to drain.

Run the [borrow checks](#dispatch-and-borrowing) and add
`sanitize.thread.vulkan-ownership.linux-x86_64`,
`test.CompositorRendererLinuxTests.linux-x86_64` and
`test.LinuxHostIntegrationTests.linux-x86_64`. For an external application
of the platform products, such as a sample, set `NUCLEUS_TEST_DRM_RENDER_NODE` to the qualified render node and
`VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation`. Inspect validation
messages as well as the exit status. Without the node the consumer
checks shader packaging and invalid inputs only. With it, submit seven
two-pass frames with fresh color, depth and export targets. Drop their
public owners between frames. Drain once after wrapping the three-slot
ring twice.

The counting driver in `VulkanTransferOwnershipTests` uses real Swift
owners and synthetic entry points. Fail each semaphore or fence in a
three-image batch. Require no live objects after rollback. A borrowed
swapchain image never enters the destruction count. Reuse the same raw
handle for a replacement device, reject a mixed-generation frame and
check that an armed old presentation still needs its own fence.
Reject a copy during recording and again at submit. While holding
completion, require no pool reset or early destruction, allow another
slot to finish, and reject tickets from both that slot and a replacement
device. Device loss must never certify a successful copy. For sync-file
and DMA-BUF imports check the retained pipe writer to avoid confusing
descriptor reuse with a leak.

Linux runs `20261219T172733.014Z-159690936` and
`20261219T173157.152Z-740277106` supplied 19 binding tests, the two
ThreadSanitizer ownership tests, 27 renderer binding tests, 145 compositor
tests, two loader tests and 34 headless tests. The validation control
deliberately passed a null count to `vkEnumeratePhysicalDevices` and
required one error. The release-order cases required zero. The compiler
also rejected queue and command-buffer ownership and consuming a borrow
as an owner. The generator and the Mac SDK consumer passed.

Final replay `20261219T174010.974Z-3203869215` passed 17 DRM compositor and 44
window tests on an RTX 4090 with a virtual display, including cross-device
writeback, rejected frames, late copies and client release. The Android
host cross-compiled. Synthetic replacement covers ownership and completion
with reused identities. Recheck live acquisition, discard, replacement
and presentation on Android hardware when available.

### Skia binds memory outside its allocator's lock

On December 22 the validation layer reported once, in `gpu-drm`, that
`vkMapMemory` and `vkBindBufferMemory` used one `VkDeviceMemory` from two
threads. Graphite's `VulkanBuffer` and `VulkanTexture` call the bind commands
directly, while its memory allocator maps blocks under a lock of its own. Two
recorders whose buffers share a block can therefore overlap. Vulkan requires
exclusive access for the map. No wrong pixels or loss have been traced to it,
and it fails whichever test counts validation errors at that moment.

Fix it in Skia, by binding through the allocator. Take it up when Skia is
next patched, or when the error returns.

## Command cost

Compare the generated Swift call with a direct C call through the same
resolved function type. Use identical argument storage, compiler
optimization, work counts and target. Keep the loop inside each language.
Feed both a recording sink that consumes every argument and verify its
observed command order and values. Time a separate run with an opaque
minimal sink. Prevent dead-code elimination and measure harness overhead.

Then record real barriers, copies and batches of draws on the same device.
Compare empty, single and many-element workloads. Separate argument
preparation, command encoding, driver work, submission and GPU time.
Measure allocations, temporary bytes, reference traffic, loader lookups
and cold initialization. Inspect optimized code when a difference persists.
Require no binding-induced per-command heap allocation, intermediate
command stream, lookup, implicit wait or extra submission.

Use the [paired measurement rules](render-benchmarking.md#acceptance-and-reporting).
Freeze the direct-call noise allowance before measuring candidates. Require
equivalent commands, validation and pixels and no encoding regression
beyond allowance. Retain build inputs, hardware, raw observations and
unresolved cases. Use [native render qualification](native-render-qualification.md)
for the separate decision to adopt a rendering operation.

A [probe on the compositor device](native-render-qualification.md#native-frames-on-the-compositor-device)
set the direct-call baseline before the generated commands exist.
Hand-written Swift calls through the resolved function types matched a
C encoder's arguments and cost 1.1 to 1.3 ns per command through a
counting sink against 1.3 to 1.4 ns for C built with `-Os`. On the
NVIDIA driver a 16-command frame encoded in 1.71 to 1.82 µs in both
languages and a 1,036-command frame in 11.3 to 12.5 µs. Swift allocated
nothing. The driver allocated three times per command buffer for both.
Hold the generated commands to that baseline.

Measure the build that ships, with `collider test deployed-VulkanTests.linux-x86_64`.
The `release` build that other lanes run keeps modules resilient, so there
each generated call crosses a library boundary and costs about 3.4 ns more
than C. An unoptimized test loop adds another 10 ns.

On December 22, in the `deployed` build on the workstation, with a barrier,
an image copy and a buffer upload in turn, median of 60 alternating trials
of 60,000 commands each and shared CPU load:

| Sink | Elements | Generated Swift | C |
| --- | --- | --- | --- |
| Reads every argument | 1 | 15.28 ns | 15.27 ns |
| Reads every argument | 64 | 597.9 ns | 597.9 ns |
| Counts only | 1 | 2.04 ns | 1.40 ns |
| Counts only | 64 | 2.21 ns | 1.40 ns |

Both languages delivered the same commands and arguments. The remaining
0.6 to 0.8 ns is the call's own function: it fills the C structure on the
stack, checks that each count fits 32 bits and calls the driver directly.
Its code allocates nothing and looks nothing up. At 1,036 commands that is
under 1 µs, inside the driver's own 1.2 µs spread. The generated commands
have not been timed through the NVIDIA driver.
