# Nucleus SDK

> **Use at your own risk.** Experimental builds can cause system instability,
> data loss or service interruptions. Nucleus comes without warranty to the
> extent permitted by law. See the [Apache 2.0 license](https://www.apache.org/licenses/LICENSE-2.0)
> and the SDK's `LICENSE`, `NOTICE` and `THIRD-PARTY-NOTICES.txt`.

The Swift package for building apps and games on [Nucleus](https://github.com/nucleus-os/nucleus).
It is generated from a verified revision of the Nucleus repository and published as version
tags; `main` holds the newest. Changes go to the Nucleus repository, not here.

Use the [latest version](https://github.com/nucleus-os/nucleus-sdk/releases/latest):

```swift
.package(url: "https://github.com/nucleus-os/nucleus-sdk", .upToNextMinor(from: "<latest version>"))
```

`swift package update` then takes only versions that keep the API you build
against. A version that removes or changes public API raises the middle
number, and you move to it by changing the requirement. Its
[release](https://github.com/nucleus-os/nucleus-sdk/releases) lists what
it breaks and what else changed. `from:` would accept every version below 1.0,
the breaking ones included.

Build and distribute the app with the runtime from the same resolved SDK.
The package does not check the version of a separately installed runtime.

Each platform's package is also published on its own, as soon as that
platform's checks pass and before the version that serves both. Its commit
carries the tag `platform/<target>/<package digest>` for `linux-x86_64` or
`macos-arm64`, and the tag's message names the Nucleus revision it was built
from. An app for that one platform can pin the commit:

```swift
.package(url: "https://github.com/nucleus-os/nucleus-sdk", revision: "<commit>")
```

The package identity, products and imports are the same, and the package
fails to load on any other platform, naming the one it supports. A pinned
revision never updates. Replace it with the version requirement above once a
version carries the change, and run `swift package update`.

Products:

- `Nucleus` includes NucleusUI and the app model. Use `View(flow:)` or
  `View(grid:)` with `setArrangedBody` for automatic layout. Read logical
  frames, insets, overflow and baselines from `view.layoutResult`.
- `NucleusGPU` provides math, device interfaces, profiling, Metal 4 and Linux
  Vulkan 1.4 direct drawing. Use `RenderDevice` for shared triangle passes.
  The Linux `NucleusShaders` build plugin compiles annotated Slang entry
  points to SPIR-V. See the [SDK skill](skills/nucleus-sdk/SKILL.md#gpu-frames-in-a-window)
  for supported targets and buffer layouts.
- `NucleusFoundation` provides shared low-level utilities.
- `NucleusDesktop` exposes the Linux desktop host and window contracts.
- `NucleusSessionProtocol` provides the Linux desktop session channels.

For layout clients migrating from the standalone products, remove the
`Aufbau` and `AufbauCore` dependencies and rebuild with `import Nucleus`.
Use unqualified names such as `LayoutStyle` and `LayoutGrid` in place of
`AufbauCore.LayoutStyle` and `AufbauCore.LayoutGrid`. These values now
belong to NucleusUI. Move placement to arranged views and implement
`measure(_:)` on custom leaves. The standalone tree, host protocol and
solver entry points have been removed. This change breaks source and binary
compatibility.

For portable app targets use `.interoperabilityMode(.Cxx)` and set the package's
`cxxLanguageStandard: .cxx20`. NucleusFoundation works with plain Swift.
Both platforms use Swift 6.4 and `swift build`.

- macOS 27 on Apple silicon with Xcode uses dynamic XCFrameworks. SwiftPM
  places them beside command-line products. Give the executable target
  this linker setting so dyld finds them there. App bundles should embed
  and sign the frameworks under `Contents/Frameworks` and use the corresponding
  runpath.

  ```swift
  linkerSettings: [
      .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path"], .when(platforms: [.macOS]))
  ]
  ```

- Linux on x86_64 with glibc 2.43 or newer (Ubuntu 26.04 LTS or newer), with the official
  swift.org toolchain, builds from source with a Skia artifact bundle and needs
  the distribution's development packages for the system libraries the
  SDK links:

  ```sh
  sudo apt install libdrm-dev libgbm-dev pkgconf libwayland-dev libvulkan-dev libxkbcommon-dev libfontconfig-dev \
    libfreetype-dev libsystemd-dev zlib1g-dev
  ```

  An application runs on a processor of the x86-64-v3 level, which adds AVX2,
  BMI2 and FMA: Intel's Core processors since Haswell and AMD's since
  Excavator. The Skia bundle is compiled for it and says so, and a program
  the GNU linker links from it is refused by the loader on a lesser
  processor.

  Nucleus is linked into the program. To link the Swift runtime in as well, so
  that the program runs without a Swift installation, name the directory where
  the toolchain keeps its C++ interoperability libraries:

  ```sh
  swift build -c release --static-swift-stdlib \
    -Xlinker -L"$(swiftc -print-target-info | jq -r .paths.runtimeResourcePath)/linux"
  ```

- API documentation: <https://nucleus-os.github.io/nucleus-sdk/>
- Samples: <https://github.com/nucleus-os/samples>

## Agent skill

This repository is also a Claude Code plugin marketplace whose `nucleus-sdk` skill teaches an
agent to build on the SDK:

```text
/plugin marketplace add nucleus-os/nucleus-sdk
/plugin install nucleus-sdk@nucleus-os
```

Add `#<version>` to the marketplace to pin the skill to the SDK version a project uses.
