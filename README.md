# Nucleus

Nucleus is a Swift 6.4 platform for native applications and operating-system UI rendered with Skia Graphite over Vulkan.

## Architecture

All first-party runtime code belongs to the single SwiftPM package rooted at `Package.swift`:

- `core/` owns the portable render and UI core plus the Android application host.
- `react-native/` owns the React Native platform, Hermes, Fabric, and native RN stack.
- `compositor/compositor-core/` and `compositor/compositor/` own the Linux Wayland/DRM render server and executable.
- `shell/` owns the out-of-process native Swift desktop shell.
- `config/`, `session/`, and `platform-linux/` own shared runtime services and platform contracts.
- `swift-vulkan/`, `swift-wayland/`, and `swift-tracy/` are root-package targets, not separately selected build tiers.

The compositor links no React runtime. The shell is an ordinary Wayland client and communicates with compositor policy through typed session channels.

The separate `collider/` package provides the checkout build, test, install, and run tool. Its `collider/engine/` package owns the reusable execution kernel. Collider consumes the runtime package only through `NucleusSessionProtocol`.

Every Swift target enables C++ interoperability. Swift/C++ seams carry opaque handles and scalars, and throwing C++ entry points are contained behind `noexcept` bridges.

## Toolchains and native SDKs

Nucleus builds on and for Apple Silicon Macs and x86_64 Linux. It does
not build the Swift compiler, Swift driver, LLVM, Clang, SwiftPM,
SourceKit-LSP, DocC, or another host toolchain, and it compiles no Swift
runtime: every platform uses its stock Swift toolchain and that toolchain's own
C++ standard library.

macOS development and Collider use the selected Xcode 27 compiler and
developer tools. Linux builds natively on an Ubuntu 26.04 or newer x86_64 host
with swift.org's Swift 6.4, inside Collider's bubblewrap sandbox, from the
host toolchain and the declared Ubuntu packages in `tools/linux-packages.txt`,
and links against Ubuntu 26.04's packages. There is no cross-building, builder
image, or Linux container. Android uses the official Android Swift SDK
artifact. CI runs entirely on GitHub-hosted runners under the
[hosted CI plan](docs/hosted-ci-plan.md), which also deletes the remaining
target Swift SDK assembly (`collider build swift-sdk`).

## Setup and verification

Clone with submodules, then install Collider once. On macOS setup validates
Xcode; on Linux it requires Ubuntu 26.04 or newer on x86_64, installs the
packages in `tools/linux-packages.txt`, and installs swift.org's Swift 6.4
where the host has none:

```sh
git clone --recurse-submodules git@github.com:nucleus-os/nucleus.git
cd nucleus
./collider-setup.sh
```

Setup does not build workspace artifacts. Thereafter the installed `collider`
command is the only supported entrypoint. It derives the host environment and
uses SwiftPM to refresh its executable whenever the active checkout's
Git/toolchain source fingerprint changes, so no shell environment script or
manual Collider rebuild is required. Run it from any directory inside the
clone; each command materializes its own prerequisite graph:

```sh
collider doctor
collider bootstrap
collider build
collider test
```

Focused workflows include:

```sh
collider bootstrap core
collider bootstrap rn
collider build android
collider package linux-runtime
```

`collider run` builds, installs, and starts the complete DRM-owning session. Run it only from a free virtual terminal or display-manager session; it is not a nested desktop application.

Architecture and active execution plans are indexed in [docs/README.md](docs/README.md).

## License

Copyright (C) 2026 Noesis Reality LLC. Licensed under GPL-3.0; see [LICENSE](LICENSE).
