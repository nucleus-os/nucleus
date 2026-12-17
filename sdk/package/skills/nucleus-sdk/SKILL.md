---
name: nucleus-sdk
description: Build apps and games on the Nucleus SDK, including NucleusUI windows and views, standalone Aufbau layout and GPU frames. Use when a package depends on nucleus-sdk, imports Nucleus, NucleusGPU, NucleusFoundation, Aufbau or AufbauCore, or hits build errors from them.
---

# Nucleus SDK

The `nucleus-sdk` package exposes five cross-platform products and two
Linux products. On Linux, use `NucleusDesktop` to own a desktop host and
`NucleusSessionProtocol` to participate in a supervised session. An ordinary
application imports `Nucleus`. Import `NucleusDesktop` to name the host’s
`NucleusDesktopWindow`, `NucleusDesktopPopup` and `NucleusDesktopSubsurface`
handles in callbacks and stored properties.

- `Nucleus`: NucleusUI (views, controls, text, layout, events) and the app model (`App`, scenes,
  windows), with each platform's host chosen at runtime. Use `Font`, `TextRun`,
  `TextLayout` and `TextLayoutLine` through `import Nucleus`. Supply the owning
  context's `TextSystem` when laying out text.
- Select `Aufbau` for a standalone flex or grid tree. With just
  `import Aufbau`, create nodes with `LayoutTree.create(style:measure:)`,
  insert children in order and call `try tree.layout(root)`. Read each
  changed node with `try tree.result(of:)`. Frames are parent-local.
  Call `try tree.invalidateMeasurement(of:)` when callback inputs change.
  Set `LayoutStyle.flow`, `wrap`, `grow`, `shrink` and `basis` for flex.
  Set `style.grid = LayoutGrid(columns: [.maxContent, .fraction(1)])`
  for grid. Place children with zero-based `gridColumn` and `gridRow`.
  Percentages use fractions. The nearest positioned ancestor or root
  supplies an absolute box's reference edges. Hidden nodes reserve space,
  excluded subtrees have zero frames, and the host clips or scrolls.
- Select `AufbauCore` alone to borrow an existing hierarchy. Conform to
  `LayoutHost` and store one `LayoutState` per live node. Implement
  `withLayoutState(of:_:)` by calling the closure once on that state,
  for example `return body(&states[node])` with integer indices.
  Call `LayoutSolver.invalidate` on edits, including both parents of a
  move. Measure synchronously under
  the resolved content proposal. Only `layout` publishes results. Both
  layout products use plain Swift.
- `NucleusGPU` re-exports `GPUMath`, `GPUCore`, `GPUProfile` and the platform backend,
  `GPUMetal` on macOS or `GPUVulkan` on Linux.
- `NucleusFoundation` provides shared low-level utilities. Both `import Nucleus`
  and `import NucleusFoundation` expose `Point`, `Size`, `Rect` and `Transform`
  for use in public signatures. For low-level paint encoding through
  `import Nucleus`, unwrap `PaintPayload.byteCount(for:)` and
  `PaintPayload.append`. A failed append leaves the blob unchanged.
  Record the command only after receiving its offset and length.
  Use `NucleusLogging.install(maximumRecordBytes:receive:)` to receive
  bounded log lines. Keep the registration and call `cancel()` to remove
  it. Receivers can overlap and in-flight calls can finish after cancellation.

Use `Shader(sksl:arguments:)` and `.shader(shader, bounds: bounds)` in
`GraphicsContext.fill` or `stroke` for procedural local-point shading.
Load the UTF-8 source once from a copied package resource. Bind floating
point arguments in declaration order. Use `BackdropView(effect:
.gaussianBlur(sigma: 8))` below controls for a clear within-window filter.
Use `VisualEffectView` for semantic materials. Call `window.toggleFullScreen()`
from a gesture and observe `isFullScreen` or `onFullScreenChange` for confirmation.

The API reference is at <https://nucleus-os.github.io/nucleus-sdk/>, one site per published
version. See <https://github.com/nucleus-os/samples> for examples of controls,
animation, gestures, persistence and GPU rendering. Linux builds the Swift sources and uses
a Skia artifact bundle. macOS uses prebuilt dynamic XCFrameworks. Read
the public `.swiftinterface` files for the resolved macOS version.

## Depending on the SDK

Use C++ interoperability and C++20 for portable UI and GPU targets.
Foundation-only clients can use plain Swift. Missing C++ settings can cause
clang dependency scanning errors such as
`'cstdint' file not found` or `module 'TextBackendNative' requires feature 'cplusplus'`.

```swift
// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "MyApp",
    platforms: [.macOS("27")],
    dependencies: [
        .package(url: "https://github.com/nucleus-os/nucleus-sdk", from: "0.8.0")
    ],
    targets: [
        .executableTarget(
            name: "MyApp",
            dependencies: [
                .product(name: "Nucleus", package: "nucleus-sdk"),
                .product(name: "NucleusGPU", package: "nucleus-sdk"),  // for 3D work
            ],
            swiftSettings: [.swiftLanguageMode(.v6), .interoperabilityMode(.Cxx)],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path"], .when(platforms: [.macOS]))
            ])
    ],
    cxxLanguageStandard: .cxx20
)
```

- The runpath belongs on the command-line executable. SwiftPM places
  frameworks beside it. For an app bundle, embed and sign the matching
  frameworks under `Contents/Frameworks` and use `@executable_path/../Frameworks`.
- One package serves macOS 27 on Apple silicon (Xcode's Swift 6.4) and Linux on x86_64 with glibc
  2.43 or newer, such as Ubuntu 26.04 LTS (the official swift.org Swift 6.4 toolchain). Linux builds need the
  development packages for the libraries the SDK links: `libdrm-dev libgbm-dev pkgconf libwayland-dev libvulkan-dev
  libxkbcommon-dev libfontconfig-dev libfreetype-dev libsystemd-dev zlib1g-dev`, without which the
  link fails on a missing `-lwayland-client`, `-lvulkan`, or similar. Keep app code to Nucleus's API
  and put platform frameworks such as Metal behind `#if canImport(Metal)` so it builds on both.
- A Linux app needs an x86-64-v3 processor (AVX2, BMI2 and FMA: Intel Core since Haswell, AMD since
  Excavator), because the SDK's Skia is compiled for it. On an older processor the loader refuses
  the program with `CPU ISA level is lower than required`: that is the requirement, not a build
  fault.
- On Linux, `App.main()` opens Wayland windows through any compositor with xdg-shell, viewporter,
  and fractional-scale support; the window renders with Vulkan at the compositor's preferred
  scale. Input, text input, the clipboard, and external images on Linux are still to come.
- Depend with `from:`, not `exact:`. Versions are `0.N.0` tags, one per protected-main revision
  that changed the SDK. Ship the matching runtime from the resolved SDK.
  Use Swift availability for OS APIs. It cannot check a Nucleus version.
- One platform's package is published ahead of the version for both, under the tag
  `platform/<target>/<package digest>` (`linux-x86_64` or `macos-arm64`). Only an app for that one
  platform that needs a change before its version pins the tag's commit with `revision:`. The
  products and imports are the same, and the package fails to load on the other platform. Go back
  to `from:` and `swift package update` once a version carries the change.
- Developing against a local Nucleus checkout: its local SDK exports are versioned `0.9999.<n>`,
  above every published version, and a SwiftPM mirror points the package URL at the export.
  `swift package update` picks up a new export.

## An app

```swift
import Nucleus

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

- Views are main-actor classes. For manual placement use `addSubview` or
  `setBody` and override `layout()` to assign frames. Colours come from
  `effectivePalette`, which follows the system appearance.
- For automatic layout, `import Nucleus` provides the shared AufbauCore
  types. Create `let row = View(flow: .row, gap: 8, alignment: .center)`
  and call `row.setArrangedBody { title; View().grow(1); button }`.
  Use `View(flow: .column)` for vertical stacks and `View(grid:)` with
  `LayoutGrid` for tracks. Set `layoutStyle` on each member for grow,
  shrink, basis, size limits and positioning. Views default to shrink 1.
  Call `invalidateIntrinsicContentSize()` when custom leaf metrics change.
  Read fractional frames and `layoutResult` after `layoutIfNeeded()`.
  Only select the separate `Aufbau` product when you also need an owned tree.
- `requestFrames { time in … }` calls back once per display frame; time animation from
  `time.targetPresentationNanoseconds`, the presentation the frame aims at, not wall-clock time.
- Override `handleEvent(_:)` and return `.handled`, or defer to `super.handleEvent(_:)`. Events
  cover pointer, touch, scroll, magnify, rotate, and keys. A pen arrives as pointer events whose
  `pointerTool` is `.stylus` or `.eraser`, with its `pressure`. A view that takes keys overrides
  `acceptsFirstResponder` to return `true`.
- A scroll in the `.mayBegin` phase means fingers came to rest on the trackpad without moving:
  a view animating its own scroll, as `ScrollView` does when flung, stops.
- Pointer motion and scrolling arrive once per frame: a drag event's `coalescedEvents` holds
  the samples merged into it, oldest first, for a view that follows the whole stroke.
- A `Color` names the space its components are in: `Color(r:g:b:a:)` is sRGB, and
  `Color(r:g:b:a:in: .displayP3)` reaches colors outside sRGB. Bounded spaces clamp to `0...1`;
  `.extendedSRGB` keeps components outside it. Read components back in any space with
  `components(in:)`. Images keep their embedded color profile, so a Display P3 photo is not
  clipped to sRGB. An HDR photo with a gain map (Ultra HDR, ISO 21496-1) shows brighter than
  standard white as far as the display's current headroom allows, and its SDR version on a
  standard display.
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

### Linux

Use `RenderDevice & ~Copyable` for direct drawing shared between Metal and
Vulkan. The Linux backend currently accepts opaque single-sample triangle
lists and strips with a cleared BGRA8 sRGB target and optional cleared D32
depth. Keep one color target per frame. Only buffer bindings are supported.

Apply `.plugin(name: "NucleusShaders", package: "nucleus-sdk")` to the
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

`ExternalImageView` composites a Metal texture rendered outside NucleusUI. The producer:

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
from another device. The [samples repository](https://github.com/nucleus-os/samples) shows the complete pattern.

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

- Clang errors about `cstdint` or a module requiring `cplusplus`: add
  `.interoperabilityMode(.Cxx)` to every importing target and `cxxLanguageStandard: .cxx20`.
- A frame never appears: check that the texture's size equals `pixelSize`, that it was created
  on `viewport.metalDevice`, and that the ready value is signalled after the render is
  submitted.
