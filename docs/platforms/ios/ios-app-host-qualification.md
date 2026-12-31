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
| Application | [Launch](../../../frameworks/application/Sources/NucleusApp/PlatformAppHost.swift) materializes the body before `host.run()`. The materializer owns the next scene ID. [WindowScene](../../../frameworks/ui/Sources/NucleusUI/WindowScene.swift) already separates activation from terminal disconnect. | Retain declarations across [UIKit scene connections](https://developer.apple.com/documentation/uikit/managing-your-app-s-life-cycle). Preserve the existing activation and teardown semantics. |
| Input | [Events](../../../frameworks/ui/Sources/NucleusUI/Event.swift) already identify individual touch sequences. Scene insets already carry cutouts and keyboard edges. | Test gaps with native events before changing the portable API. |
| Presentation | [Application services](../../../platforms/macos/Sources/MacPresentation/MacApplicationServices.swift) share a store and executor across outputs. The [presenter](../../../platforms/macos/Sources/MacPresentation/MetalLayerPresenter.swift) combines display pacing, AppKit transition acquisition and Metal 4 feedback. | Share submission and lifetime rules. Isolate host policy and destination-specific dependencies. Removing the macOS file guards alone cannot provide Simulator support. |
| Graphics | `collider graph MacHost RendererMetal --platform macos` reaches RendererMetal through MacPresentation. The path to CompositionMetal passes through PaintingMetal. The path to GPUMetal is absent. | Qualify the application renderer independently of general GPU and GPU view products. |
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
  framework.NucleusUI.public.sdk.ios.macos-arm64 \
  framework.NucleusUI.public.sdk.ios-simulator.macos-arm64 \
  framework.PaintingMetal.sdk.ios.macos-arm64
```

- Run `20261231T024941.554Z-1962960190` verified both arm64 executables
  against the expected Mach-O platform and 27.0 minimum. The Simulator
  task booted a disposable iPad mini (A17 Pro) on 27.0 (24A434), installed
  and launched the app, collected the result and deleted the simulator.
  Two deterministic targets moved a view. Both produced a publication,
  a recorded transaction and a hit on the moved view. The scene disconnected
  and a separate 2 × 2 raster clear read back the expected RGBA pixels.
- The unsigned [device probe](../../../integration-tests/ios/Fixtures/MobileProbe/DeviceProbe.swift)
  builds Graphite painting and Metal 4 composition. It requires commit
  feedback and a positive drawable presentation time. Signing, installation,
  launch and validation on the A16 are pending. Use an explicitly selected
  phone and local provisioning. Record validation output and presentation
  separately from build success.
- Collider tests check Swift and Clang target selection, reject swapped
  binaries and incorrect minimum versions, and compare build keys. A
  fixture edit reaches its objects, link and bundle. A composer shader
  edit reaches the device bundle without rebuilding Skia. Skia settings
  affect each dependent bundle. Published SDK packaging and external
  client checks remain in Phase 8.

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

| Target | Purpose | Evidence |
| --- | --- | --- |
| iPhone 14 Pro Max, A16 | Primary development, regression and sustained-load reference | Unmeasured |
| iPhone Air, A19 Pro | Focused comparison of modern device behavior | Unmeasured |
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

## Shared regression checks

Repeat [Mac demand and transition tests](../../graphics/application-render-qualification.md#mac-application-window-demand)
on the notched 60 Hz and external 120 Hz configurations. Include ordinary
fullscreen, immersive reversal, hidden windows, idle resume and scrolling.
Preserve zero unrelated submissions and one drawable owner. Carry the
[exit flash observation](../../graphics/application-render-qualification.md#coverage-beside-the-camera)
as an attended check. Repeat Linux UI, application lifetime and Android
returning-launch checks for portable changes. Compare existing workloads
before attributing any timing change to the extraction.
