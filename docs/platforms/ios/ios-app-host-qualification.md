# iOS and iPadOS host qualification

Keep build, simulated behavior, physical presentation and distribution
evidence separate. Record the revision, toolchain, SDK, deployment floor,
runtime build, device class, configuration, validation state, fixture,
run identifier and missing evidence. Never publish device identifiers,
provisioning data or personal content.

## Source and SDK audit

December 31, 2026 UTC, source `2480501be`. Xcode 27.3 (27C47),
iPhoneOS and iPhoneSimulator SDKs 27.3, installed Simulator runtime
family 27.0. This audit preceded the mobile builds below.

| Area | Observation | Consequence |
| --- | --- | --- |
| Application | At the audit, [launch](../../../frameworks/application/Sources/BitmeadowApp/PlatformAppHost.swift) constructed every scene before `host.run()`. [WindowScene](../../../frameworks/ui/Sources/BitmeadowUI/WindowScene.swift) already separated activation from terminal disconnect. | Retain declarations across [UIKit scene connections](https://developer.apple.com/documentation/uikit/managing-your-app-s-life-cycle). Preserve the existing activation and teardown semantics. |
| Input | [Events](../../../frameworks/ui/Sources/BitmeadowUI/Event.swift) already identify individual touch sequences. Scene insets already carry cutouts and keyboard edges. | Test gaps with native events before changing the portable API. |
| Presentation | [Application services](../../../platforms/apple/Sources/ApplePresentation/AppleApplicationServices.swift) share a store and executor across outputs. The [presenter](../../../platforms/apple/Sources/ApplePresentation/MetalLayerPresenter.swift) combines display pacing, AppKit transition acquisition and Metal 4 feedback. | Share submission and lifetime rules. Isolate host policy and destination-specific dependencies. Removing the macOS file guards alone cannot provide Simulator support. |
| Graphics | `collider graph MacHost RendererMetal --platform macos` reaches RendererMetal through ApplePresentation. The path to CompositionMetal passes through PaintingMetal. The path to GPUMetal is absent. | Qualify the application renderer independently of general GPU and GPU view products. |
| Toolchain | [Skia](../../../collider/internal/skia/prebuilt.go) sets the Mac target OS. The [Swift frontend](../../../collider/internal/framework/frontend.go) names the macOS SDK. [Apple packaging](../../../collider/internal/applesdk/apple.go) emits one macOS arm64 entry. | Share Mac build tools while keying compiled inputs and archives by destination. |

Repeat the header check with `xcrun --sdk iphoneos --show-sdk-path`
and `xcrun --sdk iphonesimulator --show-sdk-path`. Under each SDK's
`System/Library/Frameworks`, inspect Metal's `MTLDevice.h` and
`MTL4CommandQueue.h` and QuartzCore's `CAMetalDisplayLink.h`.
Both declare the display link. Only the device SDK declares
`MTLGPUFamilyMetal4` and the two `newMTL4CommandQueue` methods.
Runtime checks alone cannot compile absent declarations. Recheck
when the SDK changes, then compile and run the real path before
changing the Simulator decision.

## Mobile probe

December 31, 2026 UTC. Phase 2 changes based on `925a2a0f1`, Xcode
27.3 (27C47), SDKs 27.3, deployment 27.0. Run from the checkout on
the Mac role. Both destinations build the same [UIKit fixture](../../../integration-tests/ios/Fixtures/MobileProbe/MobileProbe.swift)
in the SDK configuration.

```sh
collider build test.ios-simulator.macos-arm64 app.MobileProbe.ios-arm64 \
  framework.BitmeadowUI.public.sdk.ios.macos-arm64 \
  framework.BitmeadowUI.public.sdk.ios-simulator.macos-arm64 \
  framework.PaintingMetal.sdk.ios.macos-arm64
```

- Run `20261231T024941.554Z-1962960190` verified both arm64 executables
  against the expected Mach-O platform and 27.0 minimum. The Simulator
  task booted a disposable iPad mini (A17 Pro) on 27.0 (24A434), installed
  and launched the app, collected the result and deleted the simulator.
  Two deterministic targets moved a view. Both produced a publication,
  a recorded transaction and a hit on the moved view. The scene disconnected
  and a separate 2 × 2 raster clear read back the expected RGBA pixels.
- The unsigned [device fixture](../../../integration-tests/ios/Fixtures/MobileProbe/MobileProbe.swift)
  now uses the shared host for Graphite painting and Metal 4 composition.
  It requires matching commit
  feedback and a positive drawable presentation time. See the first
  [physical results](#physical-rendering) on A16. Use an explicitly selected
  phone and local provisioning. Record validation output and presentation
  separately from build success.
- Collider tests check Swift and Clang target selection, reject swapped
  binaries and incorrect minimum versions, and compare build keys. A
  fixture edit reaches its objects, link and bundle. A composer shader
  edit reaches the device bundle without rebuilding Skia. Skia settings
  affect each dependent bundle. Published SDK packaging and external
  client checks remain in Phase 8.

## Shared host checks

December 31, 2026 UTC, Phase 3 changes based on `aac98e443`, same
toolchain and deployment targets as the [mobile probe](#mobile-probe).
Rerun the command above for the current fixture. One application
declares a window with a colored marker. Both builds use the
[UIKit delegate](../../../platforms/ios/Sources/UIKitHost/UIKitSceneDelegate.swift).
The device build uses the full rendering path in place of the initial
standalone texture probe.

| Check | Evidence |
| --- | --- |
| Both arm64 executables and BitmeadowUI interfaces | `20261231T031222.958Z-1572535271` passed, including the unsigned device link and both platform and deployment checks. |
| iPad mini Simulator, 27.0 | The same run launched Settings on the disposable tablet after the first recorded frame. The app reported background entry and key resignation. Returning to the app preserved scene identity and marker position. A second publication and hit test passed. Disconnect during the next callback prevented publication and a stale activation could not revive the scene. Raster readback passed. |
| Application and Android lifecycle | `20261231T031310.854Z-251521836` checked eager rollback and a failed deferred connection followed by a frame callback, hit test and another connection with a fresh ID. `20261231T030401.378Z-4226968687` exercised Android host lifecycle. The Linux UI suite reused its passing result. |
| Mac host, frame timing, presentation and viewport | Air `20261231T031207.648Z-812816501`. Studio `20261231T030952.506Z-3076570980` passed the host and presentation suites before an unrelated fixture compile error, fixed in the mobile run above. Studio timing passed in that mobile run. GPU viewport passed in `20261231T030633.813Z-2492735619`. |
| Mac display controls | Air `20261231T030912.540Z-986541708` and Studio `20261231T031050.193Z-524364833` passed ordinary transitions, immersive reversal and close, scroll after idle and Metal resume. These automated checks sample the window. Missing samples during Spaces transitions leave the attended exit check open. |

On a provisioned phone, require successful retirement and a positive
drawable time for the same submission. Verify the blue marker on a dark
background, then exercise background entry, foreground recovery and
disconnect with validation enabled. The Simulator evidence covers
neither GPU scheduling in the background nor physical pixels.

## Scene and resource lifetimes

December 31, 2026 UTC, Phase 4 changes based on `64ecfe9dd`. Same SDK
configuration as the [mobile probe](#mobile-probe). Run on the Mac role
with iOS 27.0 (24A434). Each task creates and deletes its own Simulator.

```sh
collider build app.MobileProbe.ios-arm64 test.ios-simulator.macos-arm64 \
  test.ios-simulator.compact.macos-arm64 test.ios-simulator.large.macos-arm64 \
  test.ios-simulator.ipad11.macos-arm64 test.ios-simulator.ipad13.macos-arm64
```

| Simulator | Initial bounds in points |
| --- | --- |
| iPhone SE (3rd generation) | 375 × 667 |
| iPhone 14 Pro Max | 430 × 932 |
| iPad mini (A17 Pro) | 744 × 1133 |
| iPad Pro 11-inch (M5) | 834 × 1210 |
| iPad Pro 13-inch (M5) | 1032 × 1376 |

Studio run `20261231T032530.505Z-1941140959` passed the unsigned device
build and all five background, resume and disconnect checks. All three
tablets also passed the two-session and process relaunch checks below.

The tablet [session check](../../../integration-tests/ios/Fixtures/MobileProbe/SessionCheck.swift)
asks UIKit to activate a second window scene. It replaces the second
surface 16 times, alternating view bounds between 420 × 620 and 620 × 420
points. Each deterministic frame produces one animation callback and
passes hit testing. The first window keeps its geometry and marker.
Eight explicit delegate disconnect and reconnect cycles on that scene
check increasing IDs, release of each replacement root and connection
and return to one live window. UIKit then discards the second session.
The first window still publishes. A fresh process loads the saved marker
coordinate from a document into a new root.

UIKit divides up to 1/32 of reported physical memory, capped at 96 MiB,
across live windows for image caches. Each share reserves one third for
sources and the remainder for decoded images. A synthetic memory warning
evicts both windows' resolved images and both can resolve again. Pending
readers keep their resources. Pre-warning completions cannot refill a
flushed cache. Reloading an image replaces its cache charge even while a
reader holds the old resource. GPU resources have separate renderer accounting.
The Linux UI suite passed the held-reader, trim and reload cases in
`20261231T033012.091Z-2876148768`. Renderer and frame execution checks passed or reused passing
results in `20261231T031846.029Z-2937257481` and `20261231T032621.163Z-2559147825`.

The [shared Metal tests](../../../platforms/macos/Tests/MacPresentationTests/NativeWindowTests.swift)
exposed a stale first frame on the Air in `20261231T032042.386Z-1438493304`.
The restored publisher submitted revision 2 before publishing revision 4.
A UI output now waits for its own fresh reply on return to visibility.
Eight rounds compare first-frame pixels and revisions with the active
publisher, require zero additional hidden submissions and retire all nine
frames. Another test holds two GPU submissions through layer replacement
and cache pressure. Both slots remain charged until completion and the
third frame matches a fresh render at the new size.

Air presentation run `20261231T032754.046Z-516289194` passed both cases.
The Air also passed ordinary and immersive transitions, scroll after idle
and Metal resume in `20261231T032545.683Z-1956586563`.

These checks measure logical lifetimes. See [device recovery](#a16-recovery-and-sustained-scroll)
for rotation and [physical services](#physical-service-check) for
controlled restart. Physical memory pressure, peak resident bytes,
OS eviction and background GPU submission on a phone remain open.
The cache ceiling is provisional pending those measurements.

## Interaction and accessibility

December 31, 2026 UTC, Phase 5 changes based on `6a0f6cf50`. Use the
[five Simulator tasks](#scene-and-resource-lifetimes) with the same
toolchain. Each task launches a fresh process with `--interaction` after
the background round trip. Its [fixture](../../../integration-tests/ios/Fixtures/MobileProbe/InteractionCheck.swift)
injects samples and commands at the UIKit adapter boundary, becomes the
native first responder and calls the actual UITextInput and accessibility
objects. The Simulator still uses recorded frames.

Studio run `20261231T034522.311Z-2539277536` passed all five layouts,
including the background round trip on each and the multiwindow checks
on each tablet. The unsigned device build and the shared Mac Metal
presentation suite passed in the same run. Follow-up
`20261231T034847.310Z-1713822039` exercised replacement during editing
on the mini. The new responder rejected both old focus ranges, accepted
new input and left the detached accessibility action inert.

**Retained accessibility.** Studio run `20270101T030019.802Z-1209811087`
used temporary counters in the mini and compact phone Simulator fixtures.
After requesting the elements, add 1,920 labels to the interaction page.
A clean refresh called `SceneElement.update` zero times. Editing one label
changed one shared node but rewrote every exposed element, including all
1,920 labels. An announcement changed zero nodes and also rewrote every
element. Removing the labels restored the original count. These are work
counts without device timing or spoken feedback.

Run `20270101T030427.184Z-4285800711` passed both Simulator tasks and the
unsigned device build. The permanent interaction check edits and restores
Title and verifies that the edited field and untouched Open button retain
their native identities.

**Incremental elements.** The [UIKit projection](../../frameworks/ui/accessibility-architecture.md#other-platform-bridges)
writes only changed elements. Studio runs `20270101T033449.003Z-3193227631`
and `20270101T033840.025Z-1004257906` passed all five Simulator layouts
on January 1 UTC. Count writes during refresh. Require one for a label
edit, zero for a clean pass and zero for a standalone announcement.
Check order, identity and inherited bounds through group exposure,
explicit child order and removal. Keep checking secure values and stale
actions across focus, bounds changes and surface replacement.

**VoiceOver.** On a 14 Pro Max, touch exploration first selected the
window title “Mobile” with a full-screen highlight. Looking up Open by
label in the Simulator missed this. The window now contributes its
children directly. Require Open to be the sole initial target, with
a frame covering the button. Check the first four elements after
activation. All five layouts passed in `20270101T034155.868Z-2569215551`.
On the signed device build `20270101T034134.881Z-1413819241`,
the operator selected Open, activated it by double-tap, heard “Controls
opened” and reached Title, Password and Notes in order.

**Activation while editing.** On the same phone a temporary diagnostic
in `20270101T034559.224Z-1242877280` sampled the VoiceOver target,
retained responder, native keyboard state and control frames. With the
keyboard up, exploration reached Password and Notes. Activating Notes
moved the responder there. Pressing Open again left Notes editing.
After activating Title and pressing Open, Open held VoiceOver focus
while Title kept the keyboard. All six frames stayed distinct.

In `20270101T034933.696Z-1243212890` the operator reported that dismissal
and reactivation appeared to work. Touch or swipe to explore. A swipe
right from Open should highlight and read Title while keeping the keyboard
closed. Double-tap to edit. Activate Open again and check that editing
ends. Studio run `20270101T034952.688Z-1496103066` passed two cycles
of Notes, Open and Title on the compact phone and mini. A different
button intentionally focused Notes, which retained focus. Removed and
replaced controls rejected stale actions. The earlier report of
focus moving to the Dynamic Island was outside the trace and its cause
remains unknown.

| Area | Automated check | Still required |
| --- | --- | --- |
| Contacts | Concurrent finger and stylus, distinct sequences, ordered pressure samples, independent cancellation, stale lift, mouse and button activation | Physical Pencil, pointer hover, wheel direction and trackpad momentum. Only confirmed Pencil samples enter the scene. Predictions are unused. |
| Editing | Tap focus, Japanese marked text across a bounds swap, commit and cancellation, emoji selection, replacement, Command-Z, multiline return, delete, secure context refusal and stale range rejection | Type with a real IME and hardware keyboard. Check candidate geometry, bidirectional selection, correction suggestions and dictation. UIKit supplies committed text and replacements. |
| Environment | Override the text category and compare motion preference with UIKit. Intersect synthetic docked and floating keyboard rectangles with the scene. | Change Reduce Motion during a transition. Move a real floating keyboard over the caret and rotate. Leave the inset contract unchanged until observed. |
| Accessibility | Activate a button, focus a password field, check reading order and stable element identity, suppress the secure value and reject actions from a replaced surface | Check VoiceOver focus after removal and editing rotor behavior. |
| Back | Preview, swap bounds, cancel without losing text, ignore a late end and commit once on the next attempt | Exercise a real edge swipe and system interruption. Use the focused stack once [navigation](../../frameworks/application-navigation-plan.md) supplies it. |

On a signed device, wait for the first presentation report and press
Open. Edit Title, Password and Notes. Use disposable text. Move among
all three fields without losing the keyboard. Verify masked input,
then return to plain text. Tap empty space to dismiss, then cancel
and repeat the leading-edge gesture. Check that cancellation preserves
the field contents. On tablets repeat with
two active scenes and external input. The [phone service check](#physical-service-check)
covers editing and the app switcher. It does not qualify the back gesture,
external input or physical tablets.

The [UIKit editor](../../../platforms/ios/Sources/UIKitHost/EditorInput.swift)
owns native focus across a synchronous field handoff. Each document
gets fresh positions and its own keyboard traits. A deferred return
of focus to the surface applies only to the same empty editing session.
The Simulator inspects native focus before the incoming field accepts
it, rejects stale ranges and checks dismissal outside the editors.
Verify the actual keyboard animation and tap recognizer on a phone.

December 31 UTC, Xcode 27.3. On the 14 Pro Max (iOS 27.4) the observer
confirmed uninterrupted keyboard focus and correct typing across Title,
Password and Notes in `20261231T073403.591Z-3450281405`. Compact phone
and iPad mini Simulator run `20261231T073701.152Z-3559499495` passed
the handoff, secure entry, outside-tap policy and focus release checks.
The Simulator invokes the dismissal handler directly.

On the same phone the keyboard reopened after outside dismissal in
`20261231T073640.916Z-1956656121`, but the focus ring and edits stopped
updating. A device replay showed that the native editor and retained
field had focus and accepted inserts. Frame delivery stalled after
publication with no submissions outstanding. The [Metal presenter](../../../platforms/apple/Sources/ApplePresentation/MetalLayerPresenter.swift)
kept a drawable after its reply missed the deadline. Release that
expired offer immediately while retaining demand for the next frame.
An older reply must never release a newer offer.

Launch the signed internal fixture with `--focus` in portrait. It opens
the controls and runs three tap, edit and dismissal cycles. Each
requires native and retained focus, a character added to the model,
successful GPU retirement from a subsequent publication and a return
to surface focus. Three launches of `20261231T074420.328Z-3430618282`
passed all nine cycles. This exercises the input adapter and Metal.
It cannot establish the pixels seen or the timing of a physical tap.
In a separate interactive launch the observer confirmed that both the
focus ring and new characters reappeared consistently after dismissal.
Compact phone and iPad mini passed `20261231T074436.639Z-3129862711`.
The Mac host and presentation suites passed on the Air
(`20261231T074404.654Z-2502264520`) and Studio
(`20261231T074632.846Z-126270857`).

Linux UI run `20261231T034243.423Z-3545400845` covered cancellation
with queued input and reused the Android host lifecycle result. Studio
Mac host run `20261231T034249.997Z-3037542095` passed.

## Native services

December 31, 2026 UTC, changes based on `30474098b`. Repeat the
[Simulator tasks](#scene-and-resource-lifetimes). Run clipboard and
picker automation only in the disposable Simulator. The interactive
device fixture leaves clipboard and file access to the user.

Studio iPad mini run `20261231T040317.470Z-2483601001` passed the
background round trip, two-window transfer, restoration and picker
scenarios on the [mobile probe toolchain](#mobile-probe).

Air run `20261231T041500.888Z-3649682466` on `529a3987d`, Xcode 27.3
(27C47), SDKs 27.3 and Simulator 27.0 (24A5380i), passed the compact
phone and mini plus the unsigned device link. Both switched appearance,
copied and pasted multiline text, cancelled by delegate and by task,
verified staged bytes and checked export cleanup. The mini also kept
a 192 × 128 UIKit thumbnail alive across the pressure notification and
compared its encoded pixels with a fresh thumbnail. This exercises the
fixture's UIKit reader separately from production GPU resources.
Linux UI run `20261231T040631.313Z-2966593556` checked that native lift
can cancel the touch without prematurely completing the drag.

| Service | Automated evidence | Remaining observations |
| --- | --- | --- |
| Snapshot protection | A private scene checks for an opaque blurred preview on resignation and releases it on activation. The empty fixture allows normal previews until an edit, paste, drop or import. | Repeat the protected phone check on tablets and with two scenes. |
| Clipboard and drag | One scene writes text to UIPasteboard and another reads and clears it. The second accepts UTF-8 bytes through an NSItemProvider and retained drop destination. Duplicate source completion is ignored. | Test paste denial and cross-window drop with real input. Only single-item copy is projected. |
| Documents | Present UIDocumentPickerViewController, cancel, then supply an app-local URL through the delegate. Verify UTF-8 import and reject a late cancellation from the previous picker. Stage an export and simulate destination selection. | Exercise external provider permission loss. The fixture does not grant itself a security scope. |
| Restoration | Persist only the activity type and document UUID from the UIKit delegate. A fresh process reconstructs the activity and reopens the transferred document into a fresh scene. | Repeat the controlled restart after actual OS eviction. |
| Image pressure | Resolve a generated 3072 × 2048 JPEG in two scenes. Issue a memory warning, verify cache eviction and resolve again. | Measure peak resident memory and GPU uploads on device. |

On a signed device press Open, edit Notes, then use Import text and
Export notes. Drag Export notes onto Notes in another window. Check
that only the note transfers. Keep password contents out of all document
and activity records.

### Physical service check

Install the internal MobileProbe, then launch with `--services`.
Use only disposable values. Keep the app's console attached. It reports
scene transitions and whether the opaque cover is above the surface.
Determine what the switcher actually displays by observation.

The [preview](../../../platforms/ios/Sources/UIKitHost/PrivacyPreview.swift)
uses only the root fill and visible background rectangles among the
first 64 immediate children. Coarse layout and colors can remain visible.
Never include text, image pixels or a capture of the drawable. Apply
one Dual Kawase downsample and upsample on a 32 × 64 grid, transposed
in landscape. The CPU path needs no GPU submission after suspension.
An opaque system background backs the image if creation fails.

Entering the switcher can leave a scene inactive without entering the
background. Cover a private scene on resignation. A paste read in that
scene can also trigger resignation. Keep its existing foreground image
through the interruption, including the interval between receiving
the paste and UIKit dismissing the alert. A pending read is a proxy
for authorization. Other foreground interruptions during that read
can also stay visible. Always cover a private scene on
[background entry](https://developer.apple.com/documentation/uikit/uiscenedelegate/scenedidenterbackground(_:))
and keep it covered until active, even if the paste completes meanwhile.

1. Press Open, edit Title, Password and Notes, enter the switcher and
   return. Check that the preview hides the fields and the app recovers.
2. Cancel Import text. Export notes to Files, then import that file.
   Require Notes matched. The fixture compares the original note bytes
   in memory. It exports neither the title nor the password.
3. Copy disposable text in another app and press Paste notes. If UIKit
   prompts, require the scene to remain visible behind the alert and
   through dismissal. Check the result, lift the export button and
   cancel away from the destination.
4. Return Home. After background entry, relaunch with `--services` and
   `--terminate-existing`. A match requires UIKit to return the document
   UUID on the new connection. The protected fixture file supplies only
   the comparison value. Never restore the form or infer OS eviction
   from a developer-requested restart.

December 31 UTC, before the blurred preview, Studio run `20261231T071153.223Z-2463283938`,
Xcode 27.3 (27C47), iPhone 14 Pro Max on iOS 27.4. The observer saw a
black switcher preview and the form returned on activation. The scene
reported a cover on resignation and removed it on return. The observer
cancelled the Files picker, exported the note and matched its bytes on
reimport. The observer also pasted a word from another application
and saw a drag preview before cancelling the lift. A full background
round trip kept the cover until activation and produced a timed retired
drawable on return. After a second background entry the developer tools
terminated only MobileProbe. The new process received the matching
synthetic document through UIKit and confirmed presentation. This does
not establish provider revocation behavior or memory-pressure eviction.

Two inactive-to-active transitions timed out waiting for presentation
without a guaranteed visual change. The device fixture now changes
the marker color on reactivation. It leaves normal host scheduling
untouched. In `20261231T071559.593Z-2912729819` the observer saw the
color change on every switcher return with the public scene uncovered.
The initial and last activation each retired a drawable without a
timestamp. Count visible recovery separately from timing. Compact
phone and iPad mini Simulator checks passed interaction, background
and return in `20261231T071415.991Z-339077088`. The mini also completed
sixteen session cycles and the fresh-process restoration check.

December 31 UTC on the same device, `20261231T072050.610Z-2354755411`.
The observer confirmed a blurred switcher card with no readable text
and a visible scene behind Allow Paste. Completing the read before
reactivation briefly brought the cover back. After moving that decision
to the scene transition, the observer reported no flash on dismissal
in `20261231T072254.183Z-3744655654`. This last result is visual only.
The Simulator fixture explicitly ends the read, edits Notes and checks
for an uncovered scene before reactivation. A separate case backgrounds
the scene during the read and requires the image to survive until active.

## Native data comparisons

Run `collider test apple-gpu.MacPresentationTests.macos-arm64 --filter AppleDataTests`
on the Mac role. The [comparison](../../../platforms/macos/Tests/MacPresentationTests/AppleDataTests.swift)
ran on the M2 Ultra in `20261231T035807.282Z-2838972134`. Each result
is the median of five warm batches after one warmup. Time excludes
source generation, GPU upload, painting and presentation.

| Batch | Shared path | Apple candidate |
| --- | ---: | ---: |
| Display P3 PNG with alpha, 3072 × 2048 into a 192 pixel box | 114.06 ms | 24.54 ms |
| Display P3 JPEG with orientation 6, same box | 3.62 ms | 2.46 ms |
| 300 repeated labels across five strings | 2.76 ms | 7.19 ms |
| 300 changing labels | 7.83 ms | 7.82 ms |

**Images.** Retain the shared decoder. On December 31, 2026 UTC the
Studio (`20261231T084121.357Z-2890269260`) and Air
(`20261231T084128.059Z-3098387111`) both reported 3072 × 2048 intrinsic
size and 192 × 128 decoded pixels for both inputs. In
[the bridge](../../../backends/skia/Sources/SkiaGraphiteBridge/Graphite.cpp)
metadata and scaling both use codec dimensions and the raster reads
encoded rows. ImageIO without transformation matched both sizes at
thumbnail scale. Applying orientation 6 alone changed JPEG to 128 × 192.
Switching only the decoder would leave layout using the wrong aspect.
Decide display orientation across platforms first. Test all rotations
and mirrors, asymmetric size limits, intrinsic size, base pixels and
paired gain maps together.

PNG shared / ImageIO medians were 100.92 / 17.39 ms and 65.15 / 12.85 ms
respectively. Both thumbnails retained a Display P3 tag. The tag and
dimensions cannot establish equivalent premultiplied samples after
resizing. Before adopting a thumbnail path, compare translucent edge
pixels in a common color space, measure peak allocation through upload
and presentation and run `ImageDecodeQueueTests` with the candidate.
Preserve cancellation as a terminal result and reject stale generations.
The Linux control covered the shared queue (`20261231T084022.433Z-861719974`).

**Text.** Retain the shared text system. The Core Text candidate builds
a typesetter and line per label. The shared path creates or reuses
immutable layouts. With 17-point system fonts and a 115-point width,
break offsets differed on all five probes spanning Latin, Arabic,
Devanagari, Japanese and emoji. Three differed at the first grapheme
caret and three in the first selection extent at a half-point tolerance.
The probes compare observed layout behavior. They do not isolate fallback
font choice or establish parity for bidirectional caret movement, glyph
reuse or painting. The same differences recurred on both Macs. Repeated
labels took 2.55 / 7.04 ms on Studio and 1.98 / 4.94 ms on Air with
shared / native layout. Changing labels took 7.34 / 7.39 and 5.10 / 4.84.
Before revisiting shaping, compare resolved fallback runs and glyph IDs
at the atlas boundary and measure reuse through presentation. Keep
the [Metal resource checks](../../graphics/application-render-qualification.md#metal-resource-checks)
separate from the data benchmarks.

## Simulator decision

Use deterministic scene recording for now. The raster readback proves
the bridge can paint pixels. It cannot feed the production frame composer
on Simulator, whose SDK lacks the Metal 4 queue. A UIKit image of that
surface would bypass scene composition, glass and presentation. Keep
visual parity and timing unmeasured until a compatible path is available.
Revisit the following checks when the SDK or renderer changes.

[Simulator uses the Mac GPU](https://developer.apple.com/documentation/metal/developing-metal-apps-that-run-in-simulator).
Naming an iPad model establishes a UI configuration. It supplies no
evidence about that tablet's GPU, refresh timing or memory limits.

1. Always run scene connection, layout, hit testing, semantic snapshots
   and input replay against a deterministic output. Verify consumed
   publications and teardown. Never report a synthetic tick as presentation.
2. Try one visible preview of the same fixture with an existing backend.
   The [raster bridge](../../../backends/skia/Sources/SkiaGraphiteBridge/Drawing.cpp)
   can draw into pixels. [RenderCore bring-up](../../../backends/skia/Sources/Renderer/render/RenderCoreBringup.swift)
   still requires a Graphite context and a [frame composer](../../../backends/skia/Sources/Renderer/render/FrameComposer.swift).
   Check those dependencies before budgeting a raster preview. Compare
   text, clipping, opacity groups, transforms, glass and image orientation
   with a fresh device render at matching logical bounds.
3. If a preview needs another compositor or silently changes semantics,
   keep the deterministic host tests and explicitly record missing visual
   coverage. Exercise tablet-sized layout fixtures on Mac as an additional
   check. Require a separate decision before shipping a limited Simulator
   product. Keep the device graph free of test renderers. Do not add a
   second production Metal backend for simulation.

## Build and package checks

- Compare Collider graph paths, plans, resolved keys and executed actions
  for device, Simulator and macOS. Vary the SDK, deployment floor, target
  triple, shader inputs, Skia configuration and one UIKit-only source
  separately. Reuse host tools. Reject reuse of target objects across
  destinations. A UIKit-only change leaves Mac application objects intact.
- Inspect binary platform and minimum OS metadata, Swift interfaces,
  link settings, resources and notices. Reject AppKit reach from UIKit,
  UIKit reach from Mac and unavailable Metal imports in Simulator clients.
  Test archive selection with both arm64 variants in the same package.
- Compile the external sample with the staged package and no checkout
  paths. Compare descriptors with the [SDK baseline](../../architecture/system-architecture-qualification.md#baseline-review).
  Exercise iOS 27.0 and the current runtime when they differ. A
  deployment setting or newer runtime alone cannot qualify the older OS.

## Scene and input checks

Run on compact and large phone layouts, iPad mini and 11- and 13-inch
iPad layouts. Use one document with independent per-scene selection.
Record layout bounds, attachment generation, callback counts, outstanding
resources and the last presented publication for each real output.

| Action | Required observation |
| --- | --- |
| Connect two sessions, fail one attachment, close and reconnect | Independent roots and input, no duplicate IDs or application construction. A stale callback cannot address a replacement. |
| Animate one scene, hide the other, complete image decode, rotate and resize | No stationary redraw loop or blocked credit. Visible work continues. The restored scene draws current content at its new scale. |
| Interrupt editing, background with work pending, resume, discard and relaunch | Honor [Metal background rules](https://developer.apple.com/documentation/metal/preparing-your-metal-app-to-run-in-the-background) across every queue. Account for scheduled work and release each lease once. Preserve committed document state. |
| Cancel multitouch and Pencil strokes, change focus during composition, attach a keyboard, move a floating keyboard | No stuck capture, duplicate commits or lost caret. Check text ranges, occlusion, focus and accessibility actions against actual controls. |
| Repeat under memory pressure | Track live and peak bytes, cache reclamation and recovery. Distinguish simulated warnings from physical pressure and process termination. |

## Physical rendering

December 31, 2026 UTC. Both Mac roles reached the A16 and A19 Pro
phones on iOS 27.4 with Developer Mode and developer services available.
Both local login sessions report a valid development identity. SSH
alone cannot use the signing key. Keep account access in the Mac login
session. No device presentation is qualified by an unsigned check.

From a Mac checkout, run `collider mobile --check` to stage the device
build in a temporary Xcode project and compare the unsigned executable
byte for byte. Add `--device "iPhone 14 Pro Max"` to check that specific
destination. Only after checking the intended model, run
`collider mobile --device "iPhone 14 Pro Max"` in a local Terminal to
let Xcode register the phone, provision the team-specific bundle and
sign it. Collider verifies its signature and installs only that fixture.
A model matching several devices requires a local UDID instead. Keep
Xcode output private. The project and signed copy are discarded after
the invocation. The reusable Collider product remains unsigned.

For a trusted checkout reached over SSH, use
`collider mobile --login-session --device "iPhone 14 Pro Max"`.
Add `--check` for an unsigned rehearsal. Sign in to the Mac desktop
as the same user first. Only the Xcode project runs in that session,
including its executable copy phase. Review the project and fixture
before invoking it. Xcode may still prompt on the Mac for new key
permissions or account access. Collider reads the public certificate
to identify the team. It loads a temporary launchd job for that build
and unloads it before signature verification and installation. It
stores no password and installs no persistent agent. Keep the phone
unlocked for deployment and launch.

Launch via `xcrun devicectl device process launch --device "$device"
--terminate-existing --console "$bundle"` with the selected device and
installed identifier. For validation, set `DEVICECTL_CHILD_MTL_DEBUG_LAYER=1`
and `DEVICECTL_CHILD_MTL_SHADER_VALIDATION=1` on that invocation. Check
the actual validation diagnostics. The interactive fixture requires a
fresh successful retirement and drawable timestamp after each activation.
Background and return to the same scene, checking the activation number.

For timing use separate launches with `DEVICECTL_CHILD_MOBILE_WORKLOAD`
set to `small`, `scroll`, `table` or `idle`. Each warms for 97 edits,
then respectively measures 250 mixed edits, 720 scrolling edits, 250
updates of a centered 1920 × 1200 point table scaled to fit, or one text
edit after two seconds without frame requests. Record the actual scale
and viewport when comparing with desktop. The trace uses host nanoseconds
with zero for unavailable timestamps. Group attempts by edit and take the
first confirmed drawable per measured edit. Keep missing edits and
unsuccessful attempts in the denominator. The edit timestamp precedes
synthetic mutation and cannot establish physical input latency. The
interval column is the difference between adjacent link targets and
can include skipped slots. A completed trace alone cannot pass a gate.

| Target | Purpose | Evidence |
| --- | --- | --- |
| iPhone 14 Pro Max, A16 | Primary development, regression and sustained-load reference | [First series](#a16-first-series), [system font](#system-font-device-series), [touch and recovery](#a16-recovery-and-sustained-scroll) |
| iPhone Air, A19 Pro | Focused comparison of modern device behavior | [System font series](#system-font-device-series) |
| iPhone 12, A14 | Oldest proposed phone GPU family for [Metal 4](https://developer.apple.com/videos/play/wwdc2025/205/) | Unmeasured |
| Physical iPad | Multitasking, Pencil, external input, memory, thermal and display behavior | Unmeasured |

Run validation first. Disable validation, capture and HUD for timing.
Record power mode, thermal state, screen scale, offered intervals and
sample counts. Separate cold launch, first edit after idle, sustained
scroll, small edits, large label updates, rotation and foreground recovery.
Correlate input, layout, publication, drawable wait, GPU completion and
presentation by frame. Report median and p99 latency, late and discarded
frames, idle wakeups, allocations and energy observations. Report 120 Hz
work against 8.33 ms and 60 Hz work against 16.67 ms only when offered.
Keep missing presentation timestamps separate. Record unavailable energy
or physical input evidence explicitly.

### A16 first series

December 31, 2026 UTC, `9657530d3`, Xcode 27.3, SDK 27.3, iOS 27.4,
3× scale, 120 Hz maximum, Low Power Mode off, nominal thermal state
at both ends of each workload. Local development signing and installation
worked. Each row is one fresh process after 97 warmup edits. The table
uses the same 1,920 labels as desktop at a smaller display footprint.
Times are nearest-rank median / p99 in milliseconds for timed results.

**Validation.** The console confirmed Metal API and GPU validation.
All 250 small, 720 scroll and 250 table edits received drawable times
and successful retirements. No Metal validation error appeared. Both
interactive starts timed out waiting for positive presentation evidence,
including one with painting warmup down from 8,289 to 69 ms. The
isolated edit retired without a timestamp. Core Text also logged
requests for private SF names with Times fallback. Check actual font
selection separately before attributing visible text to that fallback.

**Timing.** No validation, HUD or trace requested. The intervals between
targets clustered around 8.34 ms. Two intervals rounded to 119 Hz and
one to 60 Hz during scrolling. No dedicated 60 Hz test. The GPU column
covers the final composition submission alone.

| Edits | Timed / measured | Edit to publication | Publication to submit | GPU | Edit to drawable |
| --- | ---: | ---: | ---: | ---: | ---: |
| Small | 250 / 250 | 0.25 / 0.47 | 1.03 / 2.61 | 0.98 / 1.17 | 16.59 / 16.65 |
| Scroll | 718 / 720 | 0.25 / 0.58 | 1.86 / 4.40 | 1.14 / 1.29 | 16.56 / 16.64 |
| Table | 250 / 250 | 1.13 / 1.70 | 2.45 / 2.69 | 0.61 / 0.67 | 16.65 / 16.66 |

Scroll edits 179 and 579 submitted 0.05 and 0.17 ms past deadline
and returned untimed. Edits 580 and 581 appeared 4.19 and 8.36 ms
past target. No other timed edit exceeded target by 1 ms. No explicit
discard or probe overflow. After two seconds idle, all three isolated
edits finished composition within 10.14–11.70 ms of mutation, ahead
of target. All three were untimed. Exclude them from latency percentiles.

**Separate Instruments runs.** In two Metal System Traces, each last
client present request after idle matched a built-in display swap by
surface ID and the queue entry by swap ID. Request to swap took 34.69
and 25.48 ms, exceeding the desired presentation time recorded by the
swap by 13.06 and 13.07 ms. A swap does not establish optical latency.
The first trace had no application command buffer submissions between
the last warmup and the isolated edit. Current Metal allocations peaked
at 79.53 MiB and settled at 64.36 MiB. A separate Power Profiler scroll
run showed approximately 724–740 million CPU instructions per one-second
sample after startup. Display impact scored 3, CPU and GPU each 1 in
steady samples. These are relative scores. Joules, sustained thermal
behavior, idle CPU wakeups and physical input latency remain unmeasured.

**Transitions.** The interactive launch without validation produced a
timed drawable. The observer saw the controls respond after returning
Home and reopening, with black during both transitions. The host covered
every inactive window, including on the way in. Retest the empty page
with normal previews, then check protection after entering disposable
text. A second activation with correlated feedback, rotation and
disconnect under validation remain open.

December 31 UTC, fixture `38d7fb8b7`. Both Mac roles passed unsigned
login-session staging. The Studio signed, verified and installed on
the A16 through that session in `20261231T051044.522Z-903563750`.
The desktop job and staging directory were gone afterward. With Metal
API and GPU validation enabled, the observer confirmed normal exit
and return through Home twice without editing. The first drawable
retired without a timestamp. The visual check establishes continuity
only. It supplies no missing timing samples. The Simulator exercised
both normal and protected previews on compact phone and iPad mini
in `20261231T050438.812Z-4036347133`.

### System font device series

December 31, 2026 UTC, changes on `5385a8fba`, Xcode 27.3 (27C47),
SDK 27.3, deployment 27.0. Both phones ran iOS 27.4 at 3× with Low
Power Mode off, nominal thermal state at start and finish and mostly
8.33 ms target intervals. One fresh process per workload per setting.

Temporary instrumentation sampled the first character of twelve small
layouts on A16. All selected TimesNewRomanPSMT in
`20261231T051857.624Z-946118072`. Passing Core Text's system face
directly to Skia selected SF in `20261231T052034.674Z-3916116641`
and stopped the private-name warnings. Treat the first series as a
different workload. The fixture now checks family against UIKit, bold,
distinct italic face, condensed width and mixed runs with width and
spacing changes. The compact Simulator passed in
`20261231T052937.857Z-779731047`. Skia reported the italic face as
upright in style metadata despite its italic PostScript name. Glyph
parity and accurate italic metadata remain separate checks.

The A19 Pro build `20261231T052203.005Z-2504827170` used the corrected
system face. A16 build `20261231T052326.297Z-300584980` also consolidated
descriptor and paragraph fallback. Use these as separate observations,
not a controlled chip comparison.

**With Metal API and GPU validation** both phones completed small,
scroll and table without reported validation errors. A16 timed all
1,220 edits. A19 Pro timed 1,219 with one untimed scroll edit.

**Without validation** times below are median / p99 milliseconds for
confirmed edits. GPU covers final composition only. The last two columns
count submissions past deadline across all edits and confirmed drawable
times more than 1 ms past target respectively.

| Phone and workload | Timed | Edit to publication | Publication to submit | GPU | Edit to drawable | Late submit | Late drawable |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| A16 small | 249 / 250 | 0.553 / 0.933 | 2.349 / 5.366 | 1.036 / 1.211 | 16.305 / 16.580 | 1 | 2 |
| A16 scroll | 716 / 720 | 0.311 / 0.618 | 2.912 / 5.454 | 1.164 / 1.267 | 16.363 / 22.955 | 6 | 13 |
| A16 table | 250 / 250 | 1.143 / 1.680 | 2.466 / 2.685 | 0.611 / 0.767 | 16.593 / 16.655 | 0 | 0 |
| A19 Pro small | 250 / 250 | 0.285 / 0.554 | 1.322 / 3.720 | 0.907 / 1.192 | 16.471 / 16.594 | 0 | 0 |
| A19 Pro scroll | 720 / 720 | 0.173 / 0.531 | 2.296 / 4.891 | 0.995 / 1.164 | 16.477 / 16.601 | 2 | 4 |
| A19 Pro table | 250 / 250 | 1.102 / 1.777 | 2.738 / 3.019 | 0.546 / 0.560 | 16.582 / 16.661 | 0 | 1 |

After two idle seconds the first callback arrived 8.48 ms after the
edit on A16 and 5.00 ms on A19 Pro. Both submitted before deadline
and finished composition before desired presentation. Neither returned
a positive drawable time. Preserve the missing samples. The earlier
swap traces cannot supply those timestamps.

### A16 recovery and sustained scroll

Same device configuration, build `20261231T052552.161Z-3515183186`,
validation off. Set `MOBILE_WORKLOAD=touch` for a moving marker and
tap-driven background changes. Tap, rotate both ways, go Home, reopen
and tap again. Match the exact input timestamp at publication and
require successful retirement and positive drawable time. All 27 taps
matched. Median / maximum milliseconds were 13.71 / 22.57 to publication,
14.35 / 16.20 from publication to drawable and 27.56 / 35.91 end to end
from UIKit touch time. This measures a running animation, excluding
physical sensor and panel delay. The observer confirmed color changes
and return. Across five activations and two size changes all seven
initial samples retired, but only two had presentation times.

Run `MOBILE_WORKLOAD=recovery` with both Metal validations enabled.
Build `20261231T053329.796Z-3535546788` passed the strengthened font
checks, then timed retired frames at 430 × 932, 932 × 430 and 430 × 932
points through UIKit geometry requests. The fixture drove the connection
to background, observed no ticks for 500 ms, reactivated and confirmed
a timed frame in cycle two. Disconnect rejected stale activation and
stopped ticks. No validation errors appeared. Track OS eviction and
the protected preview separately in the [physical service check](#physical-service-check).

Set `MOBILE_WORKLOAD=sustained` for 7,200 scroll edits. Two runs timed
7,177 and 7,184 edits with no history overflow. The second took 60.37 s
and stayed nominal at the endpoints. Median / p99 milliseconds were
3.43 / 6.16 from callback to submit, 0.52 / 1.46 planning, 0.82 / 1.99
damage, 1.20 / 1.25 final GPU and 16.41 / 16.62 edit to timed drawable.
53 timed edits exceeded target by over 1 ms. All 16 untimed edits
were among the 20 late submissions. On those 20, median render start
to submission rose from 2.91 to 8.37 ms while median GPU time was
1.16 ms. Damage was the longest measured stage eight times and
submission six. Check thread scheduling alongside these stages before
changing pacing. Elapsed stage time includes preemption.

A separate Power Profiler run reported a median 700 million instructions
per second across 61 distinct samples with CPU impact 0.1 and display
impact 3. GPU impact was 1 in 60 samples. Relative impact cannot give
joules. Idle wakeups and longer thermal behavior remain unmeasured.

### Scroll submission stalls

December 31, 2026 UTC, instrumented `b1aef3edd`, build
`20261231T053721.168Z-2819507458`, same A16 settings. Run
`MOBILE_WORKLOAD=sustained` without Instruments or validation. With
a frame probe installed the Apple presenter samples the render thread's
CPU clock around synchronous rendering. Subtract `renderThreadNs` from
`submit - rendering` to estimate elapsed time off CPU. Exclude zero or
missing CPU samples. This difference includes waits and preemption,
plus the small difference between clock boundaries. It says nothing
about work before render entry or CPU consumed by other threads.

7,197 of 7,200 edits timed in 60.10 s. No history overflow. All reused
the plan. Median / p99 render elapsed was 1.71 / 3.53 ms, thread CPU
1.58 / 3.02 ms and the difference 0.10 / 1.52 ms. All three late
submissions were untimed. Times below are milliseconds.

| Step | Scroll phase | Callback to render | Render elapsed | Thread CPU | Difference | Longest elapsed stage |
| ---: | ---: | ---: | ---: | ---: | ---: | --- |
| 1289 | 111 | 0.51 | 8.95 | 1.82 | 7.13 | Submit 7.59 |
| 1650 | 112 | 4.19 | 4.00 | 1.95 | 2.05 | Damage 1.57 |
| 1895 | 177 | 0.32 | 9.82 | 1.90 | 7.92 | Damage 6.35 |

Compare `(step - 98) % 180` across 40 repetitions. All 40 samples at
each of these phases matched on visits, lowering, comparisons, repair
candidates, draws and damaged pixels. The phase medians were 1.68–1.77 ms
elapsed. A viewport edge did not reliably trigger a stall. Submission
misses varied between runs, so the lower count here cannot establish
an improvement. The ten timed frames over 1 ms late formed five pairs
around +4.19 and +8.36 ms. Three pairs followed the misses. All ten
submitted at least 4.39 ms before deadline.

In a separate Instruments System Trace of the same workload, select
`Bitmeadow Metal` in the thread-state table from 4 to 60 seconds. Of
11.92 s running, 11.90 s ran at Default (31). There were 133 individual
preemptions over 1 ms at that priority, including 31 over 2 ms and a
maximum of 7.53 ms. Another 103 runnable intervals exceeded 1 ms.
Interrupts were under 0.05 ms. Blocked time includes normal sleeps
between frames. The device trace supplied no fixture stdout, so these
counts cannot be joined to the three misses in the untraced run.
Profiler overhead and background load also differ. Treat scheduling
delay as a demonstrated risk, not a per-frame attribution.

### Render thread priority

December 31, 2026 UTC, A16 as above, instrumented `6fe0e9fff` build
`20261231T054645.212Z-4244614010`. Without validation or Instruments,
temporarily change only the Metal thread's requested QoS from the
fixture's synchronous submission observer. After warmup set the next
block's priority every 360 edits, two scroll cycles. Repeat Default,
User Interactive, User Interactive, Default five times in one launch.
Check the requested class on each submission. All 7,200 plans were
reused. No history overflow. Thermal state was nominal at both ends.

| Metric | Default | User Interactive |
| --- | ---: | ---: |
| Timed edits | 3,590 / 3,600 | 3,600 / 3,600 |
| Past submit deadline | 13 | 0 |
| Timed over 1 ms past target | 28 | 0 |
| Render elapsed minus thread CPU over 1 ms | 138 | 0 |
| Thread CPU median / p99, ms | 2.84 / 3.59 | 2.93 / 3.62 |
| Callback to submit median / p99, ms | 3.45 / 6.50 | 3.50 / 4.37 |
| Timed edit to drawable median / p99, ms | 16.39 / 16.62 | 16.40 / 16.61 |

Every Default block had at least eight render intervals with over
1 ms off CPU. No interactive block had one. The gain was in submission
consistency. Median CPU cost increased slightly and typical presentation
latency stayed similar. Nine of the ten untimed edits submitted late.
The comparison cannot establish an energy saving or eliminate every
cause of missing timestamps.

**Fixed policy.** Setting `Thread.current.qualityOfService` once at
render loop startup in `20261231T054823.607Z-382215355` still gave 13
misses in 7,200 edits and 6.23 ms p99 callback to submit. That build
did not check the resulting class. Use the comparison's pthread API
once on the dedicated iOS thread after GPU initialization. Leave
[Mac priority](../../frameworks/ui/native-layout-qualification.md#mac-core-placement)
unchanged. No frame-by-frame switching or pacing changes.

Build `20261231T054956.941Z-189158310` sampled User Interactive (33)
inside submissions at steps 97 and 7,200. In 60.04 s all 7,200
measured edits timed. None missed submission or exceeded target by
1 ms. Callback to submit was 3.50 / 4.40 ms median / p99, with 4.82 ms
maximum. Estimated render time off CPU peaked at 0.40 ms. Edit to
drawable was 16.38 / 16.60 ms. Recovery passed separately under Metal
API and GPU validation.

After removing the class logging, `20261231T055134.852Z-3011027308`
timed all 250 small and 250 table edits with no late submissions or
drawable times over 1 ms late. The isolated edit after idle submitted
on time and retired without a timestamp (fixture exit 2). Energy impact
and the A19 Pro response to this policy remain unmeasured.

### Isolated edits after idle

December 31, 2026 UTC, A16 on iOS 27.4, Xcode 27.3 (27C47), SDK 27.3,
deployment 27.0, changes on `9fb6e28f1`. The fixed-priority build
`20261231T055134.852Z-3011027308` had one last client present request
after two idle seconds. In Metal System Trace the next swap of that
surface came 19.32 ms later, 4.73 ms after desired presentation.

Run `MOBILE_WORKLOAD=pauses` (build `20261231T061520.570Z-1200316321`).
After warmup, stop frame requests. Change one title after requested
pauses of 50, 125, 250, 500, 1,000 and 2,000 ms, then reverse the
sequence. Sleep can overshoot. Untraced with validation off, all
twelve submitted before deadline and retired. The four after the
shortest two pauses timed. All eight after longer pauses were untimed.
This brackets a change in feedback on this device without establishing
a universal timeout.

In a separate Metal System Trace, take the last twelve
`ca-client-present-request` events. Match each surface to its next
`display-surface-swap` and join the queue by swap ID. All twelve had
swaps. Request to swap took 13.05–30.03 ms, including 19.06 and 30.03 ms
for the two longest pauses. These are independent runs. They cannot
recover individual missing drawable times or establish input-to-photon
latency. Keep the single submission, preserve untimed feedback and
avoid speculative redraws after idle.

## Independent Swift client

December 31, 2026 UTC, changes on `9fb6e28f1`, Xcode 27.3 (27C47),
SDKs 27.3, deployment 27.0. Stage an arm64 **test package** from the
Mac checkout. The [archive tasks](../../../collider/internal/applesdk/mobile.go)
select arm64 from Skia's universal libraries, resolve reachable objects,
force-link each archive and place public Swift interfaces beside it.
Xcode chooses between `ios-arm64` and `ios-arm64-simulator` in a single
XCFramework. The package exposes Bitmeadow and BitmeadowFoundation. The
Simulator has no visible renderer. Keep the package out of releases.

```sh
collider build sdk.test-package.ios
collider mobile --check --sdk-client
collider mobile --check --sdk-client --simulator
```

The [client](../../../integration-tests/ios/SDKClient.swift) uses
`@main` and public products. A temporary project gets only its source,
app metadata and the local SwiftPM package. Both builds check the
executable's arm64 architecture, destination and minimum version.
The original probe remains the default without `--sdk-client`.

| Check | Observed |
| --- | --- |
| Unsigned Xcode archive | `20261231T062533.854Z-1860473389` staged the package. Xcode archived the device client and its executable passed inspection. |
| Signed iPhone 14 Pro Max | `20261231T062313.115Z-513758773` staged the package. Development signing, verification and install succeeded. Launching with `--check-sdk` produced 430 × 932 layout and 30 frame callbacks including a color mutation. This supplies no drawable times. |
| iPhone Air, iOS 27.4 | `20261231T070135.759Z-2952626942` staged the package before resource bundling. Development signing, verification and install succeeded. The independent client laid out at 420 × 912 and exited successfully after 30 frame callbacks including a color change. |
| iPad mini Simulator 27.0 | `20261231T062356.906Z-472603303` staged the package. Xcode selected the Simulator entry and the disposable session confirmed layout at 744 × 1,133. |
| iPad mini Simulator 27.0 and 27.3 | `20261231T070607.258Z-1438192050` on the MacBook Air ran one packaged application on 24A5380i and 24C64. Both reported 744 × 1,133. The Studio independently passed 27.0 (24A434) in `20261231T070615.781Z-635691780` and reported 27.3 unavailable. |
| macOS package | `20261231T062407.813Z-4079076961` rebuilt `sdk.slice.macos`. |
| Existing host controls | `20261231T062601.602Z-2557717358` built the device probe and passed compact phone and iPad mini Simulator checks, including sixteen tablet session cycles, restoration and interaction. |

Require the deployment-floor Simulator. Repeat on the SDK-matching
runtime when installed. Verify the actual version reported by the app.
For physical checks add `--sdk-client` to the [device installation](#physical-rendering)
command. It replaces MobileProbe under the same local provisioning.
Launch that app with `--check-sdk` for the automated session or without
arguments for the interactive square. Both physical checks cover
development signing on 27.4. Keep physical 27.0, distribution archive
acceptance and hosted results separate. No published SDK or tablet
support change.

### Package resources and privacy

The package delivers [its privacy manifest](../../../sdk/ios/PrivacyInfo.xcprivacy)
through the SwiftPM source target shared by both products. Keep the
static archive and this target together. Check the finished app for
exactly one SDK resource bundle containing the manifest, license,
notice and third-party notices. Compare each with its package input
and lint the installed plist. Test the unsigned archive, Simulator app
and development-signed app separately.

Review both slices with `xcrun nm -u -o` and check the source uses when
the renderer or Skia changes. An imported symbol alone establishes
neither a runtime call nor its purpose. The device archive references
`fstat` in the [image reader](../../../backends/skia/Sources/Renderer/render/ImageDecode.swift)
and [bridge](../../../backends/skia/Sources/SkiaGraphiteBridge/Graphite.cpp)
to bound encoded file sizes. Skia and ICU also import file metadata
functions. Use app-container files for path-based decoding (C617.1).
The document picker reads scoped content into bytes. Skia's DNG
library imports `mach_absolute_time` for elapsed timing (35F9.1).
The SDK declares no tracking or data collection. Review the consuming
app's own uses separately against Apple's [reason definitions](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitypereasons)
and [packaging guidance](https://developer.apple.com/documentation/bundleresources/adding-a-privacy-manifest-to-your-app-or-third-party-sdk).

December 31 UTC, Xcode 27.3. The unsigned archive
(`20261231T070353.778Z-1421030690`), mini Simulator
(`20261231T070421.384Z-564593927`) and signed 14 Pro Max client
(`20261231T070516.211Z-3421336739`) passed the resource checks.
The signed client completed 30 callbacks at 430 × 932. The macOS
package rebuilt in `20261231T070503.039Z-3651851267`. Neither Mac
reported a valid Apple Distribution identity. Review the exported
archive privacy report before claiming distribution acceptance.

### Isolated color edits against UIKit

Use the same signed SDK client for both launches. Run Metal System Trace
with Points of Interest on the 14 Pro Max, once per mode. Keep the phone
untouched. Check that the trace includes all twelve `IdleEdit` events.

```sh
for mode in uikit bitmeadow; do
    xcrun xctrace record --device "$device" --template "Metal System Trace" \
        --instrument "Points of Interest" --time-limit 15s --output "$mode.trace" \
        --launch -- "$bundle" "--idle-$mode"
done
```

The UIKit launch bypasses the Bitmeadow runtime and changes a UIView's
background color. The Bitmeadow launch changes the corresponding view in
the SDK app. Both wait three seconds, then request sleeps of 50, 125,
250, 500, 1,000 and 2,000 ms and repeat in reverse. The first edit
includes startup idle. Use the actual signpost spacing for later edits.

From each signpost until the earlier of the next edit and 100 ms,
require one built-in display queue event and join the swap by ID.
Check Bitmeadow surface IDs against the app's present requests. UIKit
uses compositor surfaces, so its attribution relies on the isolated
sequence. Exclude ambiguous samples and keep unmatched queues untimed.
Compare the last two distinct built-in VSync request times before
each edit. These events describe system timing. Optical latency remains
unmeasured.

December 31, 2026 UTC. Build `20261231T065653.520Z-2978511539` on
iOS 27.4 with Xcode 27.3. One launch per mode, UIKit first. All
24 edits matched swaps. Times below start at the edit, in milliseconds.

| Mode | Median to queue | Median to swap | Swap after each requested two-second sleep |
| --- | ---: | ---: | ---: |
| UIKit | 19.67 | 33.37 | 30.10, 33.63 |
| Bitmeadow | 22.49 | 25.01 | 33.63, 37.31 |

The last sync interval before each of the four long-idle edits was
100.08 ms. UIKit swapped on the second subsequent sync in both cases,
after first syncs at 17.59 and 21.12 ms. Bitmeadow requested presentation
at 6.84 and 10.41 ms and swapped on the first subsequent sync both times.
Actual edit spacings were 2,105 and 2,098 ms for UIKit and 2,017 and
2,040 ms for Bitmeadow. The two paths sampled different sync phases.

Keep demand-driven wakeup and display-paced rendering. Neither the
pooled medians across different sleeps nor two long-idle samples per
mode establish a speed advantage. Both paths show variable cadence.
Reopen scheduling if phase-matched real touches repeatedly show an
extra sync before Bitmeadow swaps. This test supplies no touch timestamps
and does not establish what determined the first sync time.

## Shared regression checks

Check `collider graph MacHost ApplePresentation --platform macos` and
`collider graph UIKitHost ApplePresentation --platform ios`. Both hosts
import the presentation module directly. Keep AppKit and UIKit imports
outside it. Run `collider test MacHostTests.macos-arm64 apple-gpu.MacPresentationTests.macos-arm64 apple-gpu.RendererMetalTests.macos-arm64`
and the [device build and Simulator matrix](#scene-and-resource-lifetimes).
Check [Metal resource release](../../graphics/application-render-qualification.md#metal-resource-checks)
and [frame delivery](../../graphics/application-render-qualification.md#mac-frame-delivery-after-idle)
separately from deterministic Simulator recording.

Repeat [Mac demand and transition tests](../../graphics/application-render-qualification.md#mac-application-window-demand)
on the notched 60 Hz and external 120 Hz configurations. Include ordinary
fullscreen, immersive reversal, hidden windows, idle resume and scrolling.
Preserve zero unrelated submissions and one drawable owner. Carry the
[exit flash observation](../../graphics/application-render-qualification.md#open-and-unmeasured)
as an attended check. Repeat Linux UI, application lifetime and Android
returning-launch checks for portable changes. Compare existing workloads
before attributing any timing change to the extraction.
