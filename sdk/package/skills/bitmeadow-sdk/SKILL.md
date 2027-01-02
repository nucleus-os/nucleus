---
name: bitmeadow-sdk
description: Build apps and games on the Bitmeadow SDK, including BitmeadowUI windows, views, automatic layout and GPU frames. Use when a package depends on bitmeadow-sdk, imports Bitmeadow, BitmeadowGPU or BitmeadowFoundation, or hits build errors from them.
---

# Bitmeadow SDK

For temporary development builds, check that `bitmeadow --help` lists
`--sdk`. Use `bitmeadow build --sdk main` for one build or
`bitmeadow sdk use main` to pin that tested attempt for this worktree.
Inspect it with `bitmeadow sdk status --json` and remove the override with
`bitmeadow sdk reset`. CI requires an explicit selector. Leave
`Package.swift` and `Package.resolved` on the published version.
PR and local inputs can execute arbitrary code. Only authorize a reviewed
run or file digest with `--trust-sdk` after obtaining user approval.

The `bitmeadow-sdk` package exposes five cross-platform products and two
Linux products. On Linux, use `BitmeadowDesktop` to own a desktop host and
`BitmeadowSessionProtocol` to participate in a supervised session. An ordinary
application imports `Bitmeadow`. Import `BitmeadowDesktop` to name the host’s
`BitmeadowDesktopWindow`, `BitmeadowDesktopPopup` and `BitmeadowDesktopSubsurface`
handles in callbacks and stored properties.

For a standalone Linux desktop process, enter `BitmeadowDesktopHost.runMainLoop`
from a synchronous main entry point. Inside its main-actor closure, use
`await BitmeadowDesktopHost(configuration:asyncRenderWakeSink:)` and handle
a nil result before creating windows. Return the process exit status from
the closure. An ordinary `App` already enters the loop through `App.main()`.

- `Bitmeadow`: BitmeadowUI (views, controls, text, layout, events) and the app model (`App`, scenes,
  windows), with each platform's host chosen at runtime. Use `Font`, `TextRun`,
  `TextLayout` and `TextLayoutLine` through `import Bitmeadow`. Supply the owning
  context's `TextSystem` when laying out text.
- `BitmeadowGPU` re-exports `GPUMath`, `GPUCore`, `GPUProfile` and the platform backend,
  `GPUMetal` on macOS or `GPUVulkan` on Linux.
- `BitmeadowFoundation` provides shared low-level utilities. Both `import Bitmeadow`
  and `import BitmeadowFoundation` expose `Point`, `Size`, `Rect` and `Transform`
  for use in public signatures. For low-level paint encoding through
  `import Bitmeadow`, unwrap `PaintPayload.byteCount(for:)` and
  `PaintPayload.append`. A failed append leaves the blob unchanged.
  Record the command only after receiving its offset and length.
  Use `BitmeadowLogging.install(maximumRecordBytes:receive:)` to receive
  bounded log lines. Keep the registration and call `cancel()` to remove
  it. Receivers can overlap and in-flight calls can finish after cancellation.

`GraphicsContext` transforms follow Core Graphics. `translateBy`, `scaleBy`,
`rotateBy` and `concatenate` each change the coordinate system that later
calls and drawing use, so `translateBy(x: 10, y: 0)` then `scaleBy(x: 2, y: 2)`
draws x 3 at x 16. `AffineTransform.concatenating` applies the receiver first,
and `translatedBy`, `scaledBy` and `rotatedBy` put the new step before it.

For a picture the application computes, such as pixel art or a chart, make an
image from its pixels: `ImageResource(pixels:width:height:context: uiContext)`
takes packed RGBA bytes, and `rowStride`, `order` and `isPremultiplied` cover
other layouts. Show it with `imageView.resource = image`, and set `imageSize`
to its size in points. The image is immutable, like a `CGImage`. To show a new
frame, make another and assign it. Set `imageView.interpolationQuality = .none`,
or `context.interpolationQuality = .none` before `context.draw(image.handle,
in:)`, to enlarge pixels as flat squares. No shader or `GPUView` is needed.

Use `Shader(sksl:arguments:)` and `.shader(shader, bounds: bounds)` in
`GraphicsContext.fill` or `stroke` for procedural local-point shading.
Load the UTF-8 source once from a copied package resource. Bind floating
point arguments in declaration order. Use `BackdropView(effect:
.gaussianBlur(sigma: 8))` below controls for a clear within-window filter.
Use `VisualEffectView` for semantic materials. Call `window.toggleFullScreen()`
from a gesture and observe `isFullScreen` or `onFullScreenChange` for confirmation.
To open in fullscreen, call `window.requestPresentation(.fullScreen)` while
building the window: a request made before the window is shown applies when
it is. A browser still needs a gesture.
For an immersive workspace, check `window.supportsImmersivePresentation`
and call `window.requestPresentation(.immersive)` from a gesture. A true
result can mean the request is pending. Observe `presentationMode` or
`onPresentationModeChange`. Provide a visible exit that requests `.windowed`.
Return to windowed before switching fullscreen modes. On Mac immersive
presentation hides the menu bar and Dock in the current Space. Escape
or losing focus restores the window.

Lay out in points and never round a frame to pixels: the renderer moves the edges of
resting views, borders, separators and images to whole display pixels. Draw a divider
with `Separator`, or `GraphicsContext.fill(rect)` one point thick, and an outline with
the view's border. Both have whole pixels at every scale. A stroked `Path` keeps its
exact edges and can blur at a fractional scale.

The API reference is at <https://bitmeadowhq.github.io/bitmeadow-sdk/>, one site per published
version. See <https://github.com/bitmeadowhq/samples> for examples of controls,
animation, gestures, persistence and GPU rendering. The SDK is prebuilt on both platforms: one
static archive each. Read the public `.swiftinterface`
files in the resolved version's XCFramework under `.build/artifacts` for exact declarations.

## Depending on the SDK

Start on the latest version. This prints it:

```sh
git ls-remote --refs --tags --sort=-v:refname https://github.com/bitmeadowhq/bitmeadow-sdk '0.*' | head -1
```

```swift
// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "MyApp",
    platforms: [.macOS("27")],
    dependencies: [
        .package(url: "https://github.com/bitmeadowhq/bitmeadow-sdk", exact: "<latest version>")
    ],
    targets: [
        .executableTarget(
            name: "MyApp",
            dependencies: [
                .product(name: "Bitmeadow", package: "bitmeadow-sdk"),
                .product(name: "BitmeadowGPU", package: "bitmeadow-sdk"),  // for 3D work
            ],
            swiftSettings: [.swiftLanguageMode(.v6)])
    ]
)
```

- Bitmeadow is linked into the program. Add no linker setting or runpath, and embed no Bitmeadow
  framework in an app bundle. Remove both from a project that still has them.
- Swift 6.4.4 is the one supported version. One package serves macOS 27 on Apple silicon (Xcode
  27.3) and Linux on x86_64 with glibc 2.43 or newer, such as Ubuntu 26.04 LTS (the official
  swift.org toolchain), and Windows x86_64 with Visual Studio build tools. Linux builds need no development package beyond the toolchain's own. A
  desktop has the system libraries an app loads. A container may need `libdrm2 libfontconfig1
  libgbm1 libsystemd0 libvulkan1 libwayland-client0 libxkbcommon0`. Keep app code to Bitmeadow's API
  and put platform frameworks such as Metal behind `#if canImport(Metal)` so it builds across the supported platforms.
- Add `.interoperabilityMode(.Cxx)` only to a target that uses C++ of its own.
- A Linux app needs an x86-64-v3 processor (AVX2, BMI2 and FMA: Intel Core since Haswell, AMD since
  Excavator), because the SDK is compiled for it. On an older processor the program exits with
  `This program needs an x86-64-v3 processor`, or the loader refuses it with `CPU ISA level is lower
  than required`: that is the requirement, not a build fault.
- On Linux, `App.main()` opens Wayland windows through any compositor with xdg-shell, viewporter,
  and fractional-scale support; the window renders with Vulkan at the compositor's preferred
  scale. Input, text input, the clipboard, and external images on Linux are still to come.
- Depend with `exact:`. Any version before 0.1 may remove or change public API, and `from:` and
  `.upToNextMinor(from:)` would accept it on `swift package update`.
- To move to a newer version, read what it breaks in its release notes and in those of each version
  between, change the requirement, then fix the code:
  `gh release view <version> --repo bitmeadowhq/bitmeadow-sdk`.
- On Linux `swift build -c release --static-swift-stdlib -Xswiftc -use-ld=lld` links the Swift
  runtime in as well, so the program runs without a Swift installation. Without LLD that link fails
  on undefined CoreFoundation symbols.
- On macOS keep the dSYM of each release build. It names Bitmeadow's files and lines in crash reports.
- Use Swift availability for OS APIs. It cannot check a Bitmeadow version.
- Developing against a local Bitmeadow checkout: `swift package edit bitmeadow-sdk --path <export>` builds
  the app with an unpacked local SDK export, whatever version the manifest requires.
  `swift package unedit bitmeadow-sdk` returns to the published version.

## An app

With a CLI that lists desktop platforms in `bitmeadow --help`, run
`bitmeadow doctor`, `bitmeadow build` or `bitmeadow run` at the Swift package
root. The desktop host is the default. Use `--product NAME` for a package
with multiple executable products. Builds are for debugging. Add
`-c release` to `build` or `run` for an optimized one, with a CLI whose
`--help` lists it, and measure only that one. For this SDK's desktop hosts,
`bitmeadow run --check --capture frame.png --json` opens a window, verifies
presentation, writes its content to a new PNG and closes the application.

On Windows x86_64, use Swift 6.4.4, the Visual Studio C++ build tools and
Windows SDK 10.0.26100.0. Error STL1000 means a target enables
`.interoperabilityMode(.Cxx)` with build tools 14.52 or newer. Remove it
unless the target uses C++ of its own, which needs 14.51 or older as the
newest build tools installed.
Windows draws with Vulkan and needs a graphics driver with Vulkan 1.3 or
later. Run with `bitmeadow run --platform windows`. On Linux x86_64, add `--proton`
and inspect prerequisites with `bitmeadow doctor --platform windows --proton`.
Add `--yes` to provision the Windows toolchain
and verified GE-Proton runner without Steam. For ambiguous GPU selection,
set `BITMEADOW_TEST_DRM_RENDER_NODE` to the NVIDIA display GPU's render node.
Only set `XWIN_ACCEPT_LICENSE=1` for installation after the user accepts
the Microsoft license. A checked Proton run uses a private X server and
disposable prefix.

For Web, select an SDK with `BitmeadowWeb.json`. Check the resolved project
with `bitmeadow doctor --platform web` and add `--yes` to fetch missing
downloads. Run `bitmeadow run --platform web` for a loopback URL or
`bitmeadow run --platform web --check --capture frame.png --json` for
a headless first-frame check in Chrome or Chromium. Choose a new PNG
path. These commands require a Web-capable CLI. Use that CLI
on Linux x86_64. Keep the native SwiftPM lockfile and run
`bitmeadow build --platform web --output site` with a new output directory.
Use `--archive FILE` for a local copy of the selected download. Serve
the full site over HTTPS or localhost with `application/wasm` for Wasm.
Require Chromium with OffscreenCanvas, worker WebGPU and cross-origin
isolation. Serve every application entry and deep link with
`Cross-Origin-Opener-Policy: same-origin` and
`Cross-Origin-Embedder-Policy: require-corp`. Keep scripts and Wasm on
the same origin. Retain the generated CSP including `worker-src blob:`.
Use the CLI preview to test these headers locally.

The render pthread shares Wasm memory with the document. Keep observable
models and DOM interactions on the document thread, never block it and
use `Sendable` values for `GPUViewRenderer.Content`. The render worker
owns the device and the renderer. Report startup errors from the page
and fix the deployment before retrying.

Use the [Bitmeadow CLI](https://github.com/bitmeadowhq/cli) for Android.
From a locked Swift package on Linux x86_64, run
`bitmeadow doctor --platform android --json` to inspect prerequisites.
With consent, add `--yes` to install verified tools in the user cache.
Supply JDK 17 and host libraries separately. Use `--device SERIAL` to
check a selected Android 17 arm64 target. For a local ZIP whose SDK
commit carries `BitmeadowAndroid.json`,
resolve SwiftPM dependencies, set `BITMEADOW_ANDROID_SDKS` to an absolute
installation root and use `bitmeadow sdk install --platform android --archive FILE`
with the matching ZIP. The CLI reads the descriptor from the pinned
commit under `.build/checkouts/bitmeadow-sdk`. Keep one executable target under `Sources/`
depending only on Bitmeadow. With a matching SwiftPM lockfile, supply
`Android/application.json` (for example
`{"applicationId":"cloud.bitmeadow.beacon","target":"Beacon","entry":"BeaconApp"}`)
and run `bitmeadow build --platform android --json` from the package root.
Use `Android/assets` and `Android/res` for Android resources. This
produces a debug APK. For an authorized Android 17 arm64 device, use
`bitmeadow devices --json` then `bitmeadow run --platform android --device SERIAL --check`.
Add `--capture FILE` only for an explicit display capture. Keep the same
debug signing key for updates. Persist `$HOME/.android` across isolated
builds or supply a stable absolute `ANDROID_USER_HOME`. Gradle state
defaults to `$HOME/.gradle` unless `GRADLE_USER_HOME` is set.
The CLI refuses to replace an installation
it does not own.

```swift
import Bitmeadow

@main
struct MyApp: App {
    var body: some Scene {
        WindowGroup("My App") { RootView() }
    }
}

@MainActor
final class RootView: View {
    private let title = Label("Hello")
    private let button = Button(title: "Press me")

    override init() {
        super.init()
        addSubview(title)
        addSubview(button)
        button.onPress { [weak self] _ in self?.title.text = "Pressed" }
    }

    override func layout() {
        title.frame = Rect(x: 24, y: 24, width: bounds.size.width - 48, height: 32)
        button.frame = Rect(x: 24, y: 68, width: 160, height: 32)
    }
}
```

- Use `import Observation` and a main-actor `@Observable` class for model
  state. Have actions change the model. Conform the view to
  `ViewPropertyUpdating` and implement `func updateProperties()` without
  `override` to copy values into controls before layout. Only reads in that
  hook establish dependencies, so keep model reads out of `layout()` and
  `draw(in:)`. Use setters such as `isSelected` that invalidate their own output.
  For changed custom state use `invalidateIntrinsicContentSize()`,
  `setNeedsLayout()` or `setNeedsDisplay()` as appropriate. Bitmeadow
  handles re-registration and detach. For other inputs use
  `setNeedsUpdateProperties()`. Use `updatePropertiesIfNeeded()` when
  this view's content must be current immediately.
- Views are main-actor classes. For manual placement use `addSubview` or
  `setBody` and override `layout()` to assign frames. Colours come from
  `effectivePalette`, which follows the system appearance.
- When manual placement is independent of a child's size and baselines,
  call `setIntrinsicSizeDependency(on: child, enabled: false)` on its parent
  after adding it. A fixed table cell is one example. Re-enable before
  using its measurements for placement. Reattachment restores the default.
- For automatic layout, use `import Bitmeadow`. Create a stack with
  `View(axis: .horizontal, spacing: 8, alignment: .center)` or
  `View(axis: .vertical)`. Add members with `setArrangedBody` or
  `addArrangedSubview`. Stacks fill by default and stretch automatic
  cross sizes. Other distributions are `.fillEqually`,
  `.fillProportionally` and `.equalSpacing`. Stack spacing is a minimum.
  For explicit weights use `View(flow: .row, gap: 8)` and put
  `View().grow(1)` between a title and a button to absorb surplus.
  Use `View(grid:)` with `LayoutGrid` for tracks. Set `layoutStyle`
  on each member for basis, size limits and positioning.
  In a row, lower `layoutStyle.horizontalPriorities.compressionResistance`
  to shrink a label before its neighbors. Among growing children, lower
  `hugging` takes surplus first. Use `verticalPriorities` in columns.
  Equal priorities share by weight. A filling stack supplies unit
  weights. Explicit flexible lines respect zero weights.
  Call `invalidateIntrinsicContentSize()` when custom leaf metrics change.
  Read fractional frames and `layoutResult` after `layoutIfNeeded()`.
  Grid positions are zero-based. Percentages use fractions. `isHidden`
  collapses a member. `layoutStyle.visibility = .hidden` reserves its
  space and `.excluded` gives a zero frame. The nearest positioned
  ancestor or root supplies an absolute box's reference edges.
- For a custom arrangement assign a `LayoutContainer` to `view.layoutContainer`.
  Implement `layout(in:children:)` with `children: borrowing LayoutChildren`.
  Return the content size and call `children.place(_:at:in:)` once per
  in-flow child, including on size queries. Call `measure(_:in:)` for
  earlier offers. Keep the calculation free of side effects and reassign
  the container when its configuration changes.
- `requestFrames { time in … }` calls back once per display frame; time animation from
  `time.targetPresentationNanoseconds`, the presentation the frame aims at, not wall-clock time.
- Override `handleEvent(_:)` and return `.handled`, or defer to `super.handleEvent(_:)`. Events
  cover pointer, touch, scroll, magnify, rotate, and keys. A pen arrives as pointer events whose
  `pointerTool` is `.stylus` or `.eraser`, with its `pressure`. A view that takes keys overrides
  `acceptsFirstResponder` to return `true`.
- Use `addTracking(cursor: .grab)` on a draggable view. Web shows a
  pointing hand for enabled controls and a text cursor for editors.
  An explicit tracking cursor takes precedence. To keep a touch drag inside
  a scroll view, override `gestureRecognizerShouldBegin(_:)` on the
  dragged view and decline the enclosing scroll view's pan recognizer.
  Let other gestures follow the superclass policy.
- Recognize gestures with `addGestureRecognizer(_:)` rather than by tracking raw events:
  `TapGestureRecognizer`, `LongPressGestureRecognizer`, `PanGestureRecognizer`,
  `SwipeGestureRecognizer`, `PinchGestureRecognizer`, `RotationGestureRecognizer`, and
  `HoverGestureRecognizer`. Each calls its `action` as `state` changes. They follow UIKit: one
  wins, `require(toFail:)` orders two, and a `GestureRecognizerDelegate` lets two recognize
  together. Subclass `GestureRecognizer` for others. A recognized gesture cancels the press of
  the view under it. `ScrollView.panGestureRecognizer` pans by touch.
  Mouse drags stay with the pressed view by default. Set
  `scrollView.panGestureRecognizer.buttonMask = .left` to opt into mouse panning.
- A scroll in the `.mayBegin` phase means fingers came to rest on the trackpad without moving:
  a view animating its own scroll, as `ScrollView` does when flung, stops.
- A `ScrollView` lets fingers pull content past its edges and springs back. Choose this per axis
  with `verticalScrollElasticity` and `horizontalScrollElasticity`: `.always` also stretches
  content that fits. Pull to refresh reads `overscroll` in `onScroll`; `contentOffset` lies
  outside `minimumOffset` and `maximumOffset` meanwhile. Set `decelerationRate = .fast` with
  `restingOffset` for paging.
- Content that glides or animates moves without the application. Setting `onScroll` runs the
  application for each of those frames, so set it only on a view that must follow the offset,
  and read `contentOffset` when a single answer is enough.
- To keep something in step with a scroll, let the renderer move it instead of `onScroll`:
  `setScrollEffects(_:following:)` maps the offset to opacity, translation, scale or rotation,
  and `ScrollView.addFloatingSubview(_:for:)` holds a view in place on one axis.
- Give a `ListView` titled sections with `CollectionSnapshot(sections:)`, `makeSectionHeader` and
  `configureSectionHeader`. Headers stay at the top unless `floatsSectionHeaders` is `false`.
- Show work of unknown length with `ProgressIndicator().indeterminate()`.
- On Linux, dragged content also moves without the application, so a `ScrollView` subclass sees
  only the start and end of a gesture in `handleEvent(_:)`. One that needs every scroll event
  overrides `class var isCompatibleWithResponsiveScrolling` to return `false`.
- Pointer motion and scrolling arrive once per frame: a drag event's `coalescedEvents` holds
  the samples merged into it, oldest first, for a view that follows the whole stroke.
- A `Color` names the space its components are in: `Color(r:g:b:a:)` is sRGB, and
  `Color(r:g:b:a:in: .displayP3)` reaches colors outside sRGB. Bounded spaces clamp to `0...1`;
  `.extendedSRGB` keeps components outside it. Read components back in any space with
  `components(in:)`. Images keep their embedded color profile, so a Display P3 photo is not
  clipped to sRGB. An HDR photo with a gain map (Ultra HDR, ISO 21496-1) shows brighter than
  standard white as far as the display's current headroom allows, and its SDR version on a
  standard display.
- In root layout, read `window?.windowScene?.insets` in logical points.
  Use `safeArea` for controls clear of bars and cutouts or `unobscured` to
  include the keyboard. Backgrounds can fill the window. An immersive
  scene may also have `additionalSafeAreas` beside a cutout. Lay out
  controls entirely inside individual rectangles and keep them clear
  of `displayExclusions`. Both arrays use scene coordinates. Hosts
  without inset reporting return zero edges and empty arrays.
- On Android, read `uiContext.services.filesDirectory` from a view for the
  app's private files. Handle a missing directory and persist relative
  names, since Android supplies the current path on attachment.
  For a small Android package, use `FoundationEssentials` when it supplies
  the required APIs. Import full `Foundation` when needed. The CLI packages
  the linked runtime dependencies, including ICU for full Foundation.
- A scene's backing store follows its content: 8-bit sRGB until something draws a color beyond
  sRGB, then half-float extended sRGB. `WindowScene.displayHeadroom` says how far above
  standard white (`1`) the display shows colors now (`current`) and at most (`potential`);
  `onDisplayHeadroomChange` reports changes. A standard display has `1` for both.

## GPU frames in a window

Use `View.requestFrames` for continuous updates. Cancel the request when
the view no longer needs them. Sample motion at `targetPresentationNanoseconds`
and use successive targets for elapsed time. `deadlineNanoseconds` is optional.
Only use a deadline when the platform supplies one. A missing refresh interval
can indicate variable refresh or missing feedback. Do not add a display timer.

### GPUView

Start here for content your app draws itself. Depend on the
`BitmeadowGPUView` product, which includes `Bitmeadow` and `BitmeadowGPU`. A file
that declares views imports `Bitmeadow` too. One that only draws leaves it out, so
its own types may share names with the UI toolkit's. The view opens
the window's device, prepares on a worker, reuses images, follows the view's
size and asks for no frames while hidden or at rest. The same view code runs
on Linux, macOS, Windows, Android and the Web. Only the shaders differ.

```swift
import Foundation
import Bitmeadow
import BitmeadowGPUView

@MainActor
final class DiscView: View {
    private let viewport: GPUView<DiscRenderer>
    private var energy = 1.0

    override init() {
        viewport = GPUView(
            shaders: GPUViewShaders(
                directory: Bundle.module.resourceURL!, uniformBuffers: [0: 16])
        ) { try DiscRenderer(device: &$0) }
        super.init()
        addSubview(viewport)
        viewport.update = { [weak self] frame in
            guard let self else { return nil }
            energy *= exp(-4 * min(frame.elapsed, 0.05))
            return GPUViewUpdate(Float(energy), continues: energy > 0.001)
        }
    }

    override func layout() { viewport.frame = bounds }
}
```

- Keep `GPUView` as a child and handle input in its parent. To find the pixel
  under the pointer, scale the location by `viewport.pixelSize` over `bounds`.
- `DiscRenderer` conforms to `GPUViewRenderer`. Make it a `final class`. It
  needs no `Sendable`, and may hold ordinary mutable classes. A struct that
  holds pipelines or buffers must be `~Copyable`. Its initializer must create
  everything that can throw in local variables, then set every property.
- `makeTargets` creates what one image needs, such as uniforms and depth.
  Return a class if it holds resources. `draw` records one frame whose last
  pass draws `output`.
- `update` returns the values to draw and whether to continue. After
  `continues: false` the view rests until `setNeedsDraw()` or a new size.
  `elapsed` is zero after a rest and is not clamped after a stall.
- Declare every uniform slot with its byte count and every storage slot.
  Metal ignores both.
- `GPUViewShaders(directory:)` loads the `.spv` files the `BitmeadowShaders`
  plugin makes on Linux, and `default.metallib` on macOS. Process the `.metal`
  files as resources there. Give entry points the same names in both.
- On Windows it loads the same `.spv` files, but the plugin runs only on
  Linux. Add the files it made there as resources, or compile each entry with
  `slangc file.slang -entry NAME -target spirv -profile spirv_1_5
  -matrix-layout-column-major -o NAME.spv`.
- On Android it takes the same SPIR-V as Linux. Pass the modules in memory
  with `GPUViewShaders(modules:)`, or name a directory that holds the `.spv`
  files. Name the target's format `.gpuViewOutput` in pipelines, since Android
  has no BGRA images. The view keeps its images while the app is paused and
  shows them again when its surface returns.
- On the Web, `GPUViewShaders(entries: ["NAME"], uniformBuffers:)` loads the
  WGSL that the web build makes from the same `.slang` files. `Bundle` does not
  exist there, so choose with `#if arch(wasm32)`. A page may not block, so
  `WebGPUDevice` has no `.readback` buffers.
- For soft edges or translucency, return `encodeGPUViewOutput(color, coverage)`
  from the last fragment shader, with straight, linear color. Without it,
  edges come out too light. In Slang, `#include "BitmeadowGPUView.slangh"`, which
  the plugin finds. For Metal, copy `Shaders/BitmeadowGPUView.h` from the SDK
  package beside your shaders and include it.
- Watch `stateDidChange` for `.failed`, and call `retry()` to start over.
  macOS stops a frame that holds the GPU for about a tenth of a second, which
  arrives here as a failure.

### Linux

Use `ExternalImageView` directly for a producer with its own device.
Use `RenderDevice & ~Copyable` for direct drawing shared between Metal and
Vulkan. The Linux backend currently accepts opaque single-sample triangle
lists and strips with a cleared BGRA8 sRGB target and optional cleared D32
depth. Keep one color target per frame. Only buffer bindings are supported.

Apply `.plugin(name: "BitmeadowShaders", package: "bitmeadow-sdk")` to the
Linux target and exclude its `Shaders` directory from Swift sources.
Give each `.slang` file an annotated entry point matching its basename.
Put shared includes beside the entry files using the `.slangh` extension.
The plugin emits one column-major SPIR-V resource per entry. Read its
little-endian words from `Bundle.module` and supply the modules by name.

Wait for `ExternalImageView.dmaBufTarget` and `pixelSize`. Create the
`VulkanDevice` with that render device, only its `VulkanDevice.argb8888`
modifiers, the shader modules, uniform byte counts by binding and the set
of storage bindings. Bind set zero consistently across both stages.
For multiple passes, render into private `.rgba16Float` and optional
`.depth32Float` textures with usage `[.renderTarget, .sampled]`. Clear
and store the attachments. Declare their fragment slots with
`makeRenderPipeline(_:sampledTextures:)` on the reading pipeline,
separate from the device's buffer slots. Bind them with
`ArgumentTable.texture(_:at:)` and read with Slang `Texture2D.Load`.
Finish with a single `.bgra8UnormSrgb` presentation pass.
After submission use `withPresentationImage` to call `present` with a
`DmaBufImageFrame` using the borrowed descriptor, planes, modifier and
acquire fence. Hold each image until its release closure runs, even on
resize. Rebuild clients when moving to the new render protocol.

### macOS

`ExternalImageView` composites a Metal texture rendered outside BitmeadowUI. The producer:

1. Waits for `viewport.metalDevice` and `viewport.pixelSize`; both are nil until the view is in
   a window with a size and backing scale.
2. Creates a queue on that device with the application's shader library
   using `try MetalDevice(device: metalDevice, shaders: .library(url))`.
3. Renders into a texture exactly `pixelSize`, with usage including `.sampled`, submits the
   frame, and then calls `device.signalPresentationReady(event, value: ready)`; signalling
   inside an open frame traps.
4. Presents `MetalImageFrame(texture: device.presentationTexture(texture), event:,
   readyValue:, releaseValue:)`, with the event from `device.device.makeSharedEvent()`.
   Composition waits for
   `readyValue` on the shared event before sampling, and signals `releaseValue` once nothing
   will sample the texture again. Reuse a texture only after
   `event.signaledValue >= releaseValue`.

Keep a small ring of textures (two or three) per size, drop the ones whose size no longer
matches after a resize, and drive rendering from `requestFrames`. `present` throws
`ExternalImageError` when the view has no host, no pixels yet, a size mismatch, or a texture
from another device. The [samples repository](https://github.com/bitmeadowhq/samples) shows the complete pattern.

## GPU basics

- `GPUMath` supplies `Matrix4x4<Float>` and friends (`lookAt`, projections) over `SIMD`.
- `GPUCore` is generic over a device type; write renderers as
  `struct MyRenderer<Device: GPUDevice>` and specialize with `MetalDevice`. Resources are
  created with descriptors (`TextureDescriptor`, `RenderPassDescriptor`, …) and passed by
  handle.
- `MetalDevice` is noncopyable: pass it `inout` and keep one per renderer.
- Supply `.library(url)` for your compiled metallib or `.source(msl)` to
  compile Metal source at runtime. Handle `GPUError.shaderLibrary` if loading fails.

## When something fails

- A frame never appears: check that the texture's size equals `pixelSize`, that it was created
  on `viewport.metalDevice`, and that the ready value is signalled after the render is
  submitted.
