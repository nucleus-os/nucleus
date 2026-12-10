# Nucleus

Nucleus is a Swift 6.4 platform for native applications and operating-system UI rendered with Skia Graphite over Vulkan.

## Architecture

Collider declares every first-party Swift module and builds each as a framework with `swiftc` and `clang`; no SwiftPM manifest describes Nucleus's own build:

- `core/` owns the portable render and UI core plus the Android application host.
- `compositor/compositor-core/` and `compositor/compositor/` own the Linux Wayland/DRM render server and executable.
- `shell/` owns the out-of-process native Swift desktop shell.
- `config/`, `session/`, and `platform-linux/` own shared runtime services and platform contracts.
- `swift-vulkan/`, `swift-wayland/`, and `swift-tracy/` are binding frameworks in the same build, not separately selected build tiers.

The compositor links no React runtime. The shell is an ordinary Wayland client and communicates with compositor policy through typed session channels.

`collider/` is Collider, the Go program that builds, tests, and runs the checkout and shares its products through an attested product store; [its architecture](docs/collider-architecture.md) describes it.

Swift modules that reach C++ compile with C++ interoperability. Swift/C++ seams carry opaque handles and scalars, and throwing C++ entry points are contained behind `noexcept` bridges.

## Toolchains and native SDKs

Nucleus builds on and for Apple Silicon Macs and x86_64 Linux. It does
not build the Swift compiler, Swift driver, LLVM, Clang, SwiftPM,
SourceKit-LSP, DocC, or another host toolchain, and it compiles no Swift
runtime: every platform uses its stock Swift toolchain and that toolchain's own
C++ standard library.

macOS development uses the Xcode `collider/roles.json` declares. Linux builds
natively on an Ubuntu 26.04 or newer x86_64 host with swift.org's Swift 6.4
and the Ubuntu packages `collider/roles.json` declares, and links against
Ubuntu 26.04's packages. There is no cross-building, builder image, or Linux
container. Android uses the official Android Swift SDK artifact. CI runs
entirely on GitHub-hosted runners, as the
[CI architecture](docs/ci-architecture.md) defines.

## Setup and verification

Clone with submodules, then set up Collider once. Setup compares the machine
with its build role in `collider/roles.json`: on macOS the declared Xcode; on
Linux, Ubuntu 26.04 or newer on x86_64 with the declared packages, which
`--install` installs when they are missing, and the declared Swift release,
from swiftly or swift.org. A machine that differs builds what it cannot
fetch under its own toolchains' keys:

```sh
git clone --recurse-submodules git@github.com:nucleus-os/nucleus.git
cd nucleus
tools/collider setup --install
```

Setup also installs the `collider` command, which runs the Collider of the
checkout it is invoked in, so it works from any directory inside any clone.
Every command fetches the products protected CI already published and builds
only what is missing:

```sh
collider plan 'test.*'
collider build 'sdk.*'
collider test 'core.*'
```

`collider run` builds and starts the complete DRM-owning session. Run it only from a free virtual terminal or display-manager session; it is not a nested desktop application.

Architecture and active execution plans are indexed in [docs/README.md](docs/README.md).

## License

Copyright (C) 2026 Noesis Reality LLC. Licensed under GPL-3.0; see [LICENSE](LICENSE).
