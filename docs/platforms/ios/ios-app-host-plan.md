# iOS and iPadOS application host plan

Status: active. Phase 6 has [native service coverage](ios-app-host-qualification.md#native-services)
in Simulator and [initial data comparisons](ios-app-host-qualification.md#native-data-comparisons)
on macOS. Phase 7 has [A16 and A19 Pro measurements](ios-app-host-qualification.md#system-font-device-series)
and [A16 touch and recovery evidence](ios-app-host-qualification.md#a16-recovery-and-sustained-scroll).
The [idle investigation](ios-app-host-qualification.md#isolated-edits-after-idle)
matched edits to swaps even when timestamps were missing. Phase 8
has an [independent Swift client](ios-app-host-qualification.md#independent-swift-client)
running on both phones and [package resource checks](ios-app-host-qualification.md#package-resources-and-privacy).
Physical iOS 27.0 and distribution acceptance remain open.
The [A16 service check](ios-app-host-qualification.md#physical-service-check)
covers protected previews, paste, Files and controlled restart.
Keep provider revocation, cross-window drop and OS eviction open.

## Invariant

One Swift application and one UIKit host serve iOS 27 and iPadOS 27
or later. Each connected session owns its window, input, presentation
and cancellation. BitmeadowUI owns the view tree and interaction semantics.
Share Metal execution with macOS. UIKit and AppKit each own their
event loop, scene policy and native services.

Use a standalone Swift application with an editable, scrollable list,
an image, animated selection and a glass overlay. Add a second scene
showing the same document with independent selection and scroll state.
Use the same fixture throughout [qualification](ios-app-host-qualification.md).
Windows, editor export, Hermes and NitroUI have no role in bringing it up.
Keep the native UI review ahead of language integration.

## Phase 1 — Establish the boundaries

Complete. The [audit](ios-app-host-qualification.md#source-and-sdk-audit)
traced application launch, presentation, the graphics graph and package
assembly. The device SDK declares the Metal 4 queue API. The Simulator
SDK omits it. The current application host materializes scenes eagerly.
These findings set the build and lifecycle work below.

## Phase 2 — Build for device and Simulator

1. Teach Collider to distinguish execution on the Mac from targeting
   arm64 iOS and arm64 iOS Simulator. Use one mobile OS family with
   distinct destination identities throughout Swift, Clang, the C++
   bridges, Skia, shaders, linking, SDK interfaces and packaging. Pass
   the 27.0 deployment floor through every step. Build host tools once.
2. Produce a minimal UIKit fixture for each destination. Check launch,
   logging, test termination and result collection. Keep provisioning,
   device selection and installation outside reusable compile actions.
   Require explicit device selection. Keep signing material local.
3. Compile the real rendering dependencies for device. Probe the queue,
   compiler, library, argument tables, residency, Graphite painting,
   shared events and drawable presentation. Start with the A16. Report
   a failed capability by name before creating an unusable window.
4. Prove the Simulator graph excludes unavailable declarations, including
   public Swift interfaces. Run a host test with deterministic frame
   targets and a recorded scene. Compare the [preview options](ios-app-host-qualification.md#simulator-decision)
   before choosing a visible preview. Keep a buildable host test even
   when preview is unavailable.

**Gate.** Rebuild both destinations from the Mac role. Show the
[invalidation checks](ios-app-host-qualification.md#build-and-package-checks),
a device frame with validation enabled and a Simulator launch. Record the
preview decision. Use the current fixture for outstanding device evidence.

## Phase 3 — Connect scenes and share presentation

The [registration and attachment contract](../../frameworks/application-framework-architecture.md#scene-registration-and-attachment)
serves eager and deferred hosts. The [UIKit host](../../../platforms/ios/Sources/UIKitHost/UIKitHost.swift)
and AppKit now consume [one presentation module](../../../platforms/apple/Sources/ApplePresentation/AppleApplicationServices.swift).

1. Split application construction from scene attachment in the
   [application host](../../../frameworks/application/Sources/BitmeadowApp/PlatformAppHost.swift).
   Register reusable scene declarations once. Construct each root in
   its own UI and visual contexts when a session connects. Scope IDs
   to the host lifetime. Exercise eager desktop launch, Android's
   [returning launch](../../frameworks/application-framework-architecture.md#returning-application-launch)
   and deferred UIKit attachment. Failure of a second attachment must
   leave the first interactive.
2. Connect a UIKit scene delegate, window, view controller and
   Metal-backed view. Use the view's own bounds, display, scale and
   traits. Build the second consumer before moving Mac code. Move the
   proven common output, executor, drawable and retirement code into
   Apple presentation. Keep the existing renderer and one drawable
   source per output. Keep AppKit transition acquisition and immersive
   policy local. UIKit uses display pacing for continuous work.
3. Map activation and visibility separately. Suspend new acquisition
   and GPU submission before backgrounding, account for queued work,
   retain completion ownership and restart from current geometry.
   An inactive scene must not suspend another visible scene. Invalidate
   stale callbacks before replacement or disconnect.

**Gate.** Launch the same Swift source on a phone and in an iPad
Simulator host. Verify physical pixels on the phone and scene state on
both. Exercise one background round trip and disconnect during a frame.
Repeat the [Mac controls](ios-app-host-qualification.md#shared-regression-checks)
before accepting the extraction.

## Phase 4 — Qualify scene and resource lifetimes

Connect two sessions, resize and rotate them independently, replace
a surface, disconnect and reconnect a session, discard a session and
restore after process termination. Distinguish document state from
transient GPU state. Test asynchronous decode, publication pressure,
a hidden consumer and failure during retirement. Reuse the
[window demand checks](../../graphics/application-render-qualification.md#mac-application-window-demand).

Budget caches against measured device memory. On pressure, evict
recoverable resources and rebuild on demand. Keep every outstanding
reader safe. Resume without a stale image, duplicate animation clock
or work proportional to elapsed background time.

**Gate.** Run the [lifecycle matrix](ios-app-host-qualification.md#scene-and-input-checks).
Show bounded growth over repeated cycles, eventual release, zero
background submissions and continued progress in the other scene.

## Phase 5 — Integrate interaction and accessibility

The UIKit adapter drives the existing gesture arena, text editors and
semantic tree. The fixture owns the back preview until the portable
navigation stack supplies an eligible operation. Keep that integration
in the [navigation plan](../../frameworks/application-navigation-plan.md#phase-4--integrate-native-back-and-dismissal).

Route stable touch identities, cancellation, coalesced samples, gesture
arbitration, pointer and keyboard input through existing BitmeadowUI
events. Keep predicted Pencil samples separate from committed input.
Map UIKit safe areas and keyboard occlusion into scene points. Exercise
a floating keyboard before extending the inset contract. Resize and
rotate with a gesture or composition in progress.

Bridge UITextInput to the shared editor. Cover marked text, selection,
autocorrection, dictation, secure fields, hardware commands and undo.
Project semantic identities and actions into UIKit accessibility.
Test VoiceOver focus, text scaling, reduced motion and interactive back
cancellation using the [navigation plan](../../frameworks/application-navigation-plan.md).

**Gate.** Edit and navigate the fixture with touch, software and hardware
keyboards and accessibility. Record per-device gaps. Keep unsupported
Pencil and iPad hardware claims open for physical qualification.

## Phase 6 — Complete native services

The UIKit host now bridges scene appearance, plain text, single-item
copy, document pickers and restoration activities. The fixture transfers
a document across scenes and reopens it in a new process. Keep file and
restoration operations host-internal until an independent SDK consumer
establishes their portable contract. Retain both shared data paths.

Repeat the [native service checks](ios-app-host-qualification.md#native-services).
Each scene applies its own trait changes and projects accessibility
actions into its UI context. Verify independent appearance and one
activation with two scenes. UIKit interprets editing and menu gestures.
Only the focused editor commits. Switch fields during composition,
tap outside and refocus, then verify one edit and no secure value in
menus, accessibility or the switcher. Keep permission dialogs visible.
The scene transfer adapter accepts paste, drop and picker completions
only for a live destination. Revoke a provider and cancel a cross-window
drop. Keep security-scoped access bounded by the operation.
Use the [Apple comparisons](ios-app-host-qualification.md#native-data-comparisons)
for image downsampling and text layout. Require multilingual parity and
a measured benefit before replacing a shared implementation. Profile
resource churn before adopting additional Metal allocation policies.

**Gate.** Transfer a document between two scenes, cancel an import,
reopen after termination and exercise a large image under pressure.

## Phase 7 — Establish physical rendering and energy evidence

Measure the [device workloads](ios-app-host-qualification.md#physical-rendering)
first on A16, then on A19 Pro. Diagnose shared costs on Mac as well.
Preserve display-paced animation, bounded work, visual equivalence and
idle quiescence. Compare against the refresh intervals actually offered.

**Gate.** Publish separate validation and performance results, including
misses, exclusions and unresolved costs. Require the A16 reference to
pass correctness and recovery before expanding support claims.

## Phase 8 — Deliver the Swift SDK

Stage separate device and Simulator entries in the Apple XCFramework.
If Simulator offers only deterministic host tests, keep that entry in
the test package until a developer-facing configuration qualifies.
Preserve macOS delivery. Test the supported product list and public
interfaces with a clean external Swift application. Make missing
Simulator capabilities explicit to the developer. Validate resources,
privacy declarations, signing and a distribution archive. Schedule
unsigned builds and Simulator tests on compatible CI hosts. Keep
physical observations distinct from hosted results.

**Gate.** Install and run an independent packaged application on both
phone generations and check each staged Simulator product. Verify the oldest
supported OS independently. Publish the measured support matrix.
An unqualified tablet or older GPU does not block phone engineering.

## Phase 9 — Close hardware coverage

Verify the A14 floor on iPhone 12 and the tablet matrix on physical
iPad hardware. Include Pencil, split and resizable windows, scene
restoration, keyboard, pointer, display changes and sustained rendering.
Repeat the signed archive check for distribution acceptance. Track
unavailable devices as unmeasured until those runs exist.

**Gate.** Close only with device evidence for every advertised tier.
Keep the qualification procedure and update the runtime architecture,
SDK support table and execution index to match the delivered host.

## Independent consumers

After Phase 8, qualify [GameController](../../engine/bitmeadow-game-input-plan.md)
with the standard gamepad layout, reconnect and focus changes. Exercise
native audio sessions through interruption and route changes. Keep
[NitroUI](../../frameworks/nitro-ui/nitro-ui-platform-plan.md) subject to
its own prerequisites and verify ahead-of-time execution in a signed
mobile app. None of these exercises substitutes for the Swift fixture.
