# Android Swift/Java qualification plan

Status: active. Phase 3 passes the disposable guest and Pixel 7 Pro checks.
Agent iteration and migration closure remain open.

## Invariant

The Android library uses generated swift-java bindings for ordinary Swift/Java
API and a narrow handwritten JNI surface only for Android platform objects that
the generated interface cannot represent directly. `AndroidJNI` imports
`AndroidCore` through the selected swift-java and JNI-core commits; there
is no separate C facade between those Swift targets.

Generated `AndroidHost` and `AndroidRenderHost` calls carry ordinary values.
Each looper closes its own confined Swift arena. Handwritten Surface and
AssetManager entry points use the weak monotonic `AndroidHostRegistry`; the ID
is never a native memory address, never reused, and never extends host lifetime.
Kotlin owns the Android view and lifecycle integration while Swift owns retained
Nucleus state and rendering.

The source migration, Gradle tasks, generated bindings, JNI library packaging,
and registry implementation are complete. This plan owns end-to-end
qualification only.

## Phase 1 — Qualify generated and handwritten boundaries

Regenerate swift-java sources, compile the Android Swift products with the
official Android Swift SDK, and run the generated API, registry lifetime,
Surface, AssetManager, exception, and teardown tests.

Gate: generated sources are reproducible, JNI symbols resolve from the packaged
libraries, and late calls through a retired registry ID fail safely.

## Phase 2 — Qualify Gradle packaging

Run `collider build android.project android.sdk-project`. The release
AAR must contain the application JNI bindings and the shared Kotlin host,
with no qualification classes or test assets. The isolated Gradle consumer
loads this AAR as a file. Only the debug qualification AAR carries the
test controls. Each AAR must contain classes and
metadata with no native libraries. The APK must contain exactly the staged
arm64 libraries and notices, with the extra Vulkan layer only in the
validation lane. Verify signatures and alignment. Check the ELF dependency
list, loader paths, symbol ownership and 16 KiB load segments before and
after packaging. Check both link maps for static Swift runtime inputs.
The [resolver tests](../../../collider/internal/androidapp/runtime_test.go)
exercise a missing transitive library and conflicting providers.

Run `collider test android-cli-emulator.linux-x86_64` to build Beacon
against the installed SDK package without network or repository access and
run it on a virtual device. It needs `/dev/kvm` and no GPU.
Require a verified APK signature, the packaged Beacon asset and Beacon's
color on the screen.

The [Beacon check](../../../collider/internal/androidstandalone/standalone.go)
also rejects full Foundation, FoundationInternationalization and
`lib_FoundationICU.so` in every signed revision. SwiftJava loads
FoundationEssentials. The [isolated SDK consumer](../../../collider/internal/android/testdata/consumer/Sources/Probe/Probe.swift)
exercises the other case by importing Foundation for file persistence.
Keep the runtime resolver driven by ELF dependencies for both cases.

For a dependency audit, inspect `.swift1_autolink_entries` and undefined
symbols in `libNucleus.a`, then compare `assets/nucleus-runtime.json`
and the compressed and uncompressed entries in each signed APK.
The archive can request a library even when the app never uses the
corresponding feature. Image header reads now use libc on Android and
Linux. Renderer math uses the platform math library. Android shader
directory enumeration uses FoundationEssentials.

With Swift 6.4.4 and the same arm64 Beacon source, the initial signed
debug APK fell from 40,094,702 bytes to 20,669,442 bytes. The three
removed libraries occupied 19,425,392 compressed bytes and 47,870,880
uncompressed bytes. After first paint the emulator's Beacon process mapped
only FoundationEssentials from this family. The isolated consumer still
packaged all three.
These file sizes do not measure resident memory. Check physical device
memory separately with identical content and lifecycle state.

Export the distribution candidate independently of the fixture.

```sh
collider build android.distribution \
  --output android.distribution:zip=.nucleus/NucleusAndroid-arm64-v8a.zip \
  --output android.distribution:descriptor=.nucleus/NucleusAndroid.json
```

Compare the ZIP and inner manifest digests with the descriptor. Require
the same verified files to feed the isolated build. The release ZIP
contains neither an installation receipt nor a fixture pin.
To inspect the installation, export the tar with
`collider build android.bundle --output android.bundle:tree=.nucleus/android-bundle.tar`.
Extract it into an empty directory for `NUCLEUS_ANDROID_SDKS`.
The synthetic version and all-zero revision match only the fixture.

For [tool provisioning](../../distribution/nucleus-command-line-tool-plan.md#android-application-workflow),
use a private cache and the exported candidate with the Beacon fixture.
Keep a JDK 17 available and omit the host Swift and Android tools from
discovery. Confirm inspection reports missing dependencies without
installing them. Allow network access for `nucleus doctor --platform
android --yes`. Repeat the command with networking disabled, then build
Beacon offline with a fresh home and only the managed cache, application,
candidate and host prerequisites available. The Linux x86_64 check
produced a signed APK. Repeat against a published SDK without preinstalling
the candidate when delivery carries the Android descriptor.

For the [installed CLI](../../distribution/nucleus-command-line-tool-plan.md#standalone-cli-distribution)
check, pin a local Git commit containing the exported descriptor in
Beacon's `Package.resolved`. Stage that commit in the SDK checkout and
install the matching ZIP with `nucleus sdk install`. Stage only pinned
download inputs acquired on the host. Start without unpacked tools,
Gradle state, signing keys, developer credentials or a Nucleus source
tree. Give the offline environment a JDK 17 and access to the authorized
ADB server through a local socket. Run `nucleus doctor --platform android --yes`
and `nucleus run --platform android --device SERIAL --check --json`.
Repeat the run in fresh processes after each of two Beacon asset edits.
Keep the consumer and its home across runs. Check each packaged asset,
installed digest, new focused process, presented buffer and retained file.

Use a home different from the JVM's account directory. Without an
explicit Android user directory, the JVM previously wrote a fresh
debug key outside the persisted home. The Pixel rejected the update
with a signature mismatch and preserved the first build's data. Exercise
the CLI defaults without setting Android or Gradle user directories.
Require one debug key under the selected home across all three builds.
The installed Linux CLI passed this check on the Android 17 Pixel 7 Pro.
All three APKs carried the expected asset and presented in distinct
processes. Both updates preserved the private file. Cleanup verified
the ownership marker and final APK digest before removing Beacon.

Run `collider test android-cli-emulator.linux-x86_64` for standalone
launch. Build Beacon offline, edit its asset twice and inspect all three
signed APKs. Keep one private signing key for the run. Discover the
disposable guest through `nucleus devices --json`. Use the CLI launch
package to install each build, verify the installed digest and require
a new process and a presented SurfaceView buffer. Check the focused PNG
capture path, independently verify the blue scene and require the
private file from the first launch to survive both updates.

The Android 17 emulator passed all three revisions. The layer latency
query returned only a display period. Use the SurfaceFlinger frame
timeline instead. Match a presented buffer record to the process ID
and the current SDK activity's SurfaceView buffer layer ID. Reject
dropped records, stale layers and changes in process or focus.

For the physical check select an authorized, unlocked Android 17 arm64
phone with `NUCLEUS_TEST_ANDROID_SERIAL`. Confirm screen takeover for
`collider test android-cli-device.linux-x86_64`. Refuse any existing
`dev.nucleus.beacon` installation. Check the same presentation records
and retained file without screen capture. Remove the owned test package
at teardown.

The Android 17 Pixel 7 Pro passed the initial Beacon install and both
signed updates. Each installed APK matched its build digest and presented
a SurfaceView buffer in a new focused process. The private file survived
both updates. The package was absent after cleanup. No screen was captured.

On launch, compare the [smoke activity](../../../platforms/android/gradle/smoke-app/src/main/kotlin/dev/nucleus/android/smoke/SmokeActivity.kt)'s
process mappings with the runtime manifest. Count each file once across
all mapped segments. Require one Swift core and one concurrency provider,
one SwiftJava library, one application image and the packaged NDK libc++.
Exercise both JNI arenas through the lifecycle checks below.

## Phase 3 — Qualify on device

Run `collider test android-sdk-emulator.linux-x86_64` on Linux with KVM.
The [two-view consumer](../../../collider/internal/androidsmoke/sdk.go)
checks the release AAR with an independently linked app. Require each
view to report a distinct live host in the original process. Tap the
left view, rotate and revoke its surface. Require the selected color to
survive a new generation on that host. Tap the other view, close it and
require retirement and a fresh host with the initial color. The left
view must keep its state throughout.

Repeat with `collider test android-sdk-device.linux-x86_64` on the
unlocked Android 17 arm64 Pixel in portrait. Set
`NUCLEUS_TEST_ANDROID_SERIAL` to the authorized ADB serial and
`NUCLEUS_TEST_ANDROID_CAPTURE=1`.
The lane refuses an existing `dev.nucleus.probe`, checks focus before
input and around capture, keeps screenshots in memory and uninstalls the
probe on exit. Both lanes reopen the editor, check the packaged trail
asset, focus the Swift text field and compose and commit through Android's
input connection. Require the private note to contain `Pier`, force-stop
the package and check both restored views in a new process.

Run `collider test android-emulator.linux-x86_64` for the qualification APK.
The guest exercised the packaged arm64 app through startup, generated
and handwritten JNI calls, surface presentation, touch, pause, resume
and process recreation. Match the preferred timeline on both owners.
On the pinned 720 × 1280 guest, require the title glyphs, both regions
of the coastal thumbnail, the sun and the first waypoint. Tap Nightfall.
Require the moon and the switch color set by the animation completion.
Swipe the itinerary and require the later waypoint rail. Check that each
interaction advances the settled revision for that view and process.
Require selection and scroll position to survive pause and resume.
Repeat from the initial state after replacing the view and after process
restart. Repeat the physical checks below on the Pixel 7 Pro.

Run both consumers twice in separate processes. Reject an unknown app
and a second selection on the same host. Color Switch starts blue.
Tap the center and require copper through pause and resume, then blue
on a replacement host. Require a fresh submission with zero injected
failures. Only Cape Solis exercises the holds below.

[Frame checks](../../../collider/internal/androidsmoke/consumer.go) identify
the installed APK by SHA-256 and match a fresh launch token, consumer,
PID, view, native host and render generation. Bracket the screen check
with focused reports for the same live surface. A revoked generation
loses its submitted state. The emulator checks composed pixels. On an
authorized phone enable the capture option below for the visual check.
Without capture, record submission only. This verifies the first visible
application state, without identifying the exact first scanout buffer.

Require a key down and up during each independent hold, first after
selection and then after registering the submission fence. The smoke
scene signals the UI looper over an eventfd. Check the native key count
before releasing each hold. Revocation wakes a held owner even if the UI
listener has gone away. The first successful post follows four key events
and one injected failure. Require this again for the replacement view.
Android can restart the activity during launch. Compare the new post
count with the last stop after touch on the same view. A fixed activity
start count can match an earlier report.

The [lifecycle sequence](../../../collider/internal/androidsmoke/lifecycle.go)
runs only on the disposable emulator. Keep the replacement view and
process alive across portrait and landscape at 320 and 240 dpi. At each
step require a new post with matching view and buffer dimensions, a
settled revision, no dropped input and the artwork at its scaled position.
Restore the display settings before the next launch.
Also inspect the transition itself on the authorized phone. During the
landscape change in the validation lane, capture the replacement view
with scrcpy locked to the initial orientation. Check the circular sun
through the transition for unequal horizontal and vertical scaling.
A correct final landscape image alone cannot establish this.
On the Android 17 Pixel 7 Pro, the captured transition rotated and
crossfaded the two layouts. The sun remained circular while visible
and the portrait frame never expanded to fill the landscape bounds.

Check X down and up before activating the IME, which can consume
printable keys. Focus the Swift field by touch. Exercise composition and commit through
Android's input connection and reject a commit from a displaced connection.
Require the focused Swift field to contain `trail` after commit and
`trailx` after typing X. Log only the fixture match code. This covers the connection
contract. Keyboard-specific behavior needs separate device evidence.

Revoke a real SurfaceView before recording, after submission and after
presentation. At each hold remove the surface, require a stopped runtime,
then restore it and require a new post. Check the restored note and
its character counter above the keyboard. Dismiss the keyboard and
verify the selection and scroll position. Close during another presentation hold. Require the render
arena's retirement callback before stopping the process. The Vulkan
audit checks each acquisition, submission and presentation separately.

With explicit permission, connect a dedicated unlocked Android 17 arm64
device, authorize ADB and set `NUCLEUS_TEST_ANDROID_SERIAL` to its serial.
Run `collider test android-device.linux-x86_64` and confirm screen takeover.
The lane requires `adb` on PATH, refuses an existing smoke package,
injects touch and Home, and removes the package on exit. Inspect the
scene changes directly on the device. By default the physical lane takes
no screenshots. It scales the button tap using the current view density
and requires a newer settled revision after touch.

With permission to capture an unlocked test device, set
`NUCLEUS_TEST_ANDROID_CAPTURE=1` for that command.
Use a full-screen portrait fixture and silence notifications first.
The lane takes screenshots of the whole display with Android's `screencap`
before and after selection. It checks activity focus around each one,
checks fixture colors and screen dimensions, and saves matched PNGs under
`.nucleus/android-screen-*`. A Pixel 7 Pro stores Display P3 pixels, so
the lane converts them to sRGB by the profile in the PNG before comparing. Review the title, coastal artwork, system indicators
and sky switch. Screen captures can contain notifications. Keep them local.

Boot a pinned headless Android 17 guest using KVM and a private ADB server.
Check arm64 library loading and Vulkan before accepting any render result.
Install the smoke APK, create and resize the Nucleus view, exercise
generated API calls, Surface replacement,
AssetManager access, pause/resume, process recreation, and repeated teardown.

### Changing scenes under pressure

Run the [owner checks](../../../collider/internal/androidsmoke/concurrency.go)
in the signed emulator lane. Each process starts a fresh scene. A matching
timeline means both owners saw the same preferred target during this
generation. Polling two live clock values can miss the matching instant.
Require fresh evidence after each stage marker on the same view and PID.

- Arm UI suspension before tapping Nightfall. Once the transition is
  published, keep only the newest pending UI target. Require multiple
  submissions sampling the same revision and the moon on screen while
  the switch still offers Nightfall. Release delivery and require one
  completion, a newer settled publication and the Sunset switch.
- Hold recording after selection. Separately withhold submission fence
  observation in the audited swapchain until both slots carry new uses.
  The render looper continues serving the clock and cancellation.
  Alternate deletion and insertion in the note through seven distinct
  publications. Require the exact text after each edit, no dropped events,
  no new post during the hold and at least six superseded publications.
  Release and require a submission covering the newest edit.
- Pause with the selected request held on the first launch and both slots
  occupied on the second. Revocation must release the hold. Require fresh
  posts after resume and the same sky and scroll position. Repeat the
  lifecycle and close sequence. The swapchain audit checks each image,
  submission and presentation exactly once through device teardown.

### Physical presentation

For the confirmed physical lane above, put Perfetto v59.1
`trace_processor` on PATH and set `NUCLEUS_TEST_ANDROID_PERFETTO=1`.
Keep screen recording off. Record display mode, GPU, scanout, clock
policy, thermal state and load. The lane streams five seconds of system
tracing over ADB on each launch before input. Traces include system
process and scheduling activity. Keep the private trace and CSV under
`.nucleus/android-profile-*` local.

Leave refresh selection to Android. Compare consecutive SurfaceView
present fences to the median SurfaceFlinger vsync interval within the
overlap with complete Nucleus render callbacks and scheduler coverage.
An interval above one
and a half periods indicates a possible skipped refresh. Investigate
changes of mode separately. Reject missing tracks and lost data.
Scheduled CPU time is the intersection of the render callback with
its thread's running intervals. Wall time includes waits. SurfaceFlinger's
GPU track measures buffer queue to acquire fence, including waits.
The reference presenter publishes Graphite's Vulkan timestamp duration
as `Nucleus.gpu_ns` when the submission completes. The counter's timestamp
records observation, so do not assign the value to the callback reading
it. Allow the two in-flight slots at the ends of the trace window.
These separate distributions cannot be added to infer latency.

On the second launch, wait for ActivityManager to place the paused
process in the background.
Send it a background trim, require the callback and resume in the same
process. Rotate the activity, check the landscape buffer against the
view dimensions and replace the scene with a static publication. Require
three consecutive diagnostic samples with unchanged UI frame, render
attempt and post counts after the first successful post. The trim
exercises Android's notification path without exhausting device memory.

On the Pixel 7 Pro (Android 17 CP31.260623.005), the Mali-G710 drove
the built-in 1440 × 3120 panel through HWC display 0 at 120 Hz.
Android managed clocks with the sched_pixel CPU governor, battery saver
off and thermal status 0. Normal background services and wireless ADB
remained active. No recorder ran during the traces.

One 16.667 ms display interval coincided with a late request for the
next callback. After reserving the callback before continuous recording
and qualifying the swapchain clock, two launches yielded the following
measurements. Neither trace lost data or showed a missed refresh.

| Launch | Display intervals | Median / maximum (ms) | CPU p95 (ms) | GPU samples | GPU p95 (ms) | Queue to fence p95 (ms) |
|---|---:|---:|---:|---:|---:|---:|
| First | 583 | 8.333 / 8.519 | 5.395 | 583 | 4.047 | 3.737 |
| Second | 587 | 8.332 / 9.150 | 5.136 | 588 | 3.965 | 3.786 |

Complete display intervals and timestamp samples can differ at trace
boundaries. GPU durations span the timestamp queries around Graphite's
submitted work. They can overlap work on the CPU. Recheck
cadence after changing callback scheduling or submission behavior.

For device diagnosis, follow the app's SurfaceView layer separately
from the activity window. Correlate the Nucleus Render thread with
BufferQueue, fences and SurfaceFlinger activity in Perfetto. Check which
tracks the device exposes before interpreting a capture. A queue depth
alone cannot establish latency or a missed frame. See the Android
[BufferQueue guide](https://source.android.com/docs/core/graphics/arch-bq-gralloc)
and the [FrameTimeline coverage notes](https://perfetto.dev/docs/data-sources/frametimeline).
Keep emulator evidence limited to correctness.

### Vulkan validation on the phone

With the same unlocked test device and serial, run
`collider test android-validation.linux-x86_64` and confirm screen takeover.
Collider stages the digest-pinned arm64 Khronos layer in the debug smoke
APK before signing. The application requests synchronization validation
at instance creation. The layer stays out of the library, the ordinary
smoke APK and device settings. Read the report after device teardown.
Require zero errors after the interrupted submission and recovery on
both animated views, including replacement, rotation and close. Inspect
the smoke process's `NucleusVulkan` log on failure. Run profiling separately.

Both launches retired six devices each without errors. Each launch
reported one performance advisory when the presentation engine rotated
window-space images into landscape. Reject any other warning or repeated
advisory. Repeated creation on every suboptimal present used to trigger
that warning on every frame. Keep the rotated generation until the host
resizes it or Vulkan reports it out of date.

### Repeatable UI iteration

Collider owns the in-tree fixture. The [public CLI](../../distribution/nucleus-command-line-tool-plan.md#android-application-workflow)
applies the same session and observation rules to external applications.
Both commands use the [same Go packages](../../distribution/nucleus-command-line-tool-plan.md#shared-go-packages)
for device operations. Keep checkout discovery and smoke assertions
in Collider. The
[Cape Solis move](../../distribution/android-sdk-and-samples-plan.md#phase-4--move-cape-solis-to-samples)
must transfer the checks above to a small fixture before removing the
current reference scene.

Keep the disposable lane as the clean-start check. Build the interactive
workflow on the same pinned guest, Vulkan contract and smoke driver.
Implement it in this order.

1. Give `collider android start` a worktree-owned session with a private
   AVD, ADB server and allocated ports. Default to headless. Require
   explicit `--window` and confirmation for a visible start. Return a
   session ID, guest identity and capabilities. Make `status` and `stop`
   idempotent. Reclaim stale sessions without touching another checkout,
   an unrelated emulator or a physical device.
2. Let `deploy` build and install the current app into the warm guest.
   Keep a private signing key for that session. Preserve app data across
   edits by default and offer explicit app reset. Return the installed
   revision, process identity and surface generation so observations
   from a previous launch cannot satisfy a new check.
3. Support bounded, scriptable steps for launch, tap, swipe, text, keys,
   resize, background, resume and restart. Wait on observable conditions
   such as a new presentation for the requested generation. Use a timeout
   only to bound failure. Accept the same steps in either display mode.
4. Return structured JSON and meaningful exit codes without requiring
   an interactive terminal. Capture a PNG, viewport and density, current
   target and presentation counters, and app-scoped logs since the last
   step under `.nucleus/`. Return artifact paths on failure. Support
   pixel probes and region comparisons with a diff image. Expose native
   scene semantics when available because a SurfaceView alone cannot
   describe the controls it draws.

Gate the workflow on two successive UI edits in one boot. Drive the same
input sequence after each deploy, prove each capture belongs to its
revision, reproduce a failed pixel assertion from its artifacts and rerun
from clean app data. Check concurrent worktrees and interrupted cleanup.
Use virtual evidence for correctness only.

Gate: lifecycle and rendering behavior pass without stale registry entries,
JNI exceptions, native leaks, or crashes.

## Phase 4 — Close the migration

Move the durable JNI ownership rules into the Android architecture contract and
remove this qualification plan.
