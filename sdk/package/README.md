# Bitmeadow SDK

> **Use at your own risk.** Experimental builds can cause system instability,
> data loss or service interruptions. Bitmeadow comes without warranty to the
> extent permitted by law. See the [Apache 2.0 license](https://www.apache.org/licenses/LICENSE-2.0)
> and the SDK's `LICENSE`, `NOTICE` and `THIRD-PARTY-NOTICES.txt`.

The Swift package for building apps and games on [Bitmeadow](https://github.com/bitmeadowhq/bitmeadow).
It is generated from a verified revision of the Bitmeadow repository and published as version
tags; `main` holds the newest. Changes go to the Bitmeadow repository, not here.

## Windows support

Windows x86_64 uses Swift 6.4.4, the Visual Studio C++ build tools and the
Windows 10.0.26100.0 SDK. Build and launch a SwiftPM application with
`swift run`, which builds with the newest build tools installed. Leave
`.interoperabilityMode(.Cxx)` off a target without C++ of its own: it reads
the build tools' C++ library, and 14.52 and newer refuse the Clang in Swift
6.4.4 with error STL1000. A target that needs it builds where the newest
build tools installed are 14.51 or older. The Win32 host
requires a graphics driver with Vulkan 1.3 or later. Distribute the Swift
runtime and `icudtl.dat` alongside the executable as required by the build.

## Updating views from a model

Conform to `ViewPropertyUpdating` to read `@Observable` models before
layout. Model writes schedule a property update. Use the resulting
control state in `layout()` and `draw(in:)`.

```swift
import Bitmeadow
import Observation

@MainActor @Observable
final class Settings {
    var enabled = false
}

final class Toggle: Control, ViewPropertyUpdating {
    let settings = Settings()

    func updateProperties() { isSelected = settings.enabled }
}
```

**Migrating from SDK 0.0.9–0.0.14.** Add the conformance and remove
`override` from `updateProperties()`. Move model reads from layout
and drawing into that method. Only conforming views provide
`setNeedsUpdateProperties()` and `updatePropertiesIfNeeded()`. For custom
values, invalidate the affected measurement, layout or paint when the
value changes. Rebuild clients with this SDK.

## Web support

| Capability | Supported configuration |
| --- | --- |
| Build host | Linux x86_64, Swift 6.4.4, Python 3.12+, Node, bubblewrap, GNU tar and xz |
| Browser | Chromium with worker WebGPU, OffscreenCanvas and shared Wasm memory, one application window |
| Application | SwiftPM executable using `Bitmeadow`, and optionally `BitmeadowGPUView` |
| Deployment | Cross-origin-isolated static site served over HTTPS or localhost |

Keep Swift Observation models, input and UI updates on the document
thread. The render pthread owns Graphite and WebGPU. Send immutable
`Sendable` content to a `GPUView`. Serve every entry page and nested
navigation with `Cross-Origin-Opener-Policy: same-origin` and
`Cross-Origin-Embedder-Policy: require-corp`. Keep assets on the same
origin and preserve the generated CSP, including `worker-src blob:`.
The loader verifies the worker module before starting it. If startup
fails, the page displays the error and offers a retry with a new canvas.
Safari, Firefox and mobile browsers remain unqualified.
With a Web-capable Bitmeadow CLI,
run `swift package resolve`, then `bitmeadow doctor --platform web --yes`
and `bitmeadow run --platform web` from the application directory.
Produce a deployable site with `bitmeadow build --platform web --output site`.

## Package selection

Use the [latest version](https://github.com/bitmeadowhq/bitmeadow-sdk/releases/latest):

```swift
.package(url: "https://github.com/bitmeadowhq/bitmeadow-sdk", exact: "<latest version>")
```

Any version before 0.1 may remove or change public API, so name the one you
build against and move to another by changing the requirement. Its
[release](https://github.com/bitmeadowhq/bitmeadow-sdk/releases) lists what
it breaks and what else changed. `from:` and `.upToNextMinor(from:)` would
accept breaking versions.

On macOS, delete `.build/out` after changing the version. An incremental build
across SDK versions can fail to link with undefined symbols such as
`enum case for GPUCore.LoadOp.clear`.

Build and distribute the app with the runtime from the same resolved SDK.
The package does not check the version of a separately installed runtime.

Products:

- `Bitmeadow` includes BitmeadowUI and the app model. Use `View(flow:)` or
  `View(grid:)` with `setArrangedBody` for automatic layout. Read logical
  frames, insets, overflow and baselines from `view.layoutResult`.
- `BitmeadowGPU` provides math, device interfaces, profiling, and direct drawing
  with Metal 4, and Vulkan 1.3 or later on Linux, Android and Windows.
  Use `RenderDevice` for shared triangle passes.
  The Linux `BitmeadowShaders` build plugin compiles annotated Slang entry
  points to SPIR-V. See the [SDK skill](skills/bitmeadow-sdk/SKILL.md#gpu-frames-in-a-window)
  for supported targets and buffer layouts.
- `BitmeadowGPUView` adds `GPUView`: a view that shows what your
  renderer draws and manages its device, images, resizing and frame requests.
  It includes `Bitmeadow` and `BitmeadowGPU`. Import `Bitmeadow` as well in files
  that declare views.
- `BitmeadowFoundation` provides shared low-level utilities.
- `BitmeadowDesktop` exposes the Linux desktop host and window contracts.
- `BitmeadowSessionProtocol` provides the Linux desktop session channels.

For layout clients migrating from the standalone products, remove both
layout dependencies and rebuild with `import Bitmeadow`. Drop the old
module prefix from types such as `LayoutStyle` and `LayoutGrid`. These
values now belong to BitmeadowUI. Move placement to arranged views and implement
`measure(_:)` on custom leaves. The standalone tree, host protocol and
solver entry points have been removed. This change breaks source and binary
compatibility.

Session clients that set `SessionConfiguration.displayDevicePath` pass the
list `displayDevicePaths` instead. An empty list drives every display
device of the seat. `renderDevicePath` names only the GPU that renders for
display devices without a GPU of their own, and a session with none of
those refuses it. This change breaks source and binary compatibility.

Swift 6.4.4 is the one supported version across platforms. Build with
`swift build`. An application compiles none of Bitmeadow. A target needs `.interoperabilityMode(.Cxx)` only for C++
of its own.

- macOS 27 on Apple silicon with Xcode 27.3 uses one prebuilt static archive. An
  application needs no linker setting and has no framework to embed or sign.
- Linux on x86_64 with glibc 2.43 or newer (Ubuntu 26.04 LTS or newer) uses the official
  swift.org toolchain and one prebuilt static archive. It needs no
  development package beyond those the toolchain's own installation names.
  A desktop already has the system libraries an application loads. A
  container or server may need them:

  ```sh
  sudo apt install libdrm2 libfontconfig1 libgbm1 libsystemd0 libvulkan1 libwayland-client0 libxkbcommon0
  ```

  An application runs on a processor of the x86-64-v3 level, which adds AVX2,
  BMI2 and FMA: Intel's Core processors since Haswell and AMD's since
  Excavator. On a lesser processor the program names the requirement and exits.

  Bitmeadow is linked into the program. To link the Swift runtime in as well, so
  that the program runs without a Swift installation, build with LLD, which
  the toolchain includes:

  ```sh
  swift build -c release --static-swift-stdlib -Xswiftc -use-ld=lld
  ```

- API documentation: <https://bitmeadowhq.github.io/bitmeadow-sdk/>
- Samples: <https://github.com/bitmeadowhq/samples>

## Agent skill

This repository is also a Claude Code plugin marketplace whose `bitmeadow-sdk` skill teaches an
agent to build on the SDK:

```text
/plugin marketplace add bitmeadowhq/bitmeadow-sdk
/plugin install bitmeadow-sdk@bitmeadow
```

Add `#<version>` to the marketplace to pin the skill to the SDK version a project uses.
