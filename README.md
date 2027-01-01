# Bitmeadow

Bitmeadow is a Swift 6.4 platform for native applications, a Linux desktop
and real-time graphics. This repository includes the application frameworks,
the Wayland compositor and shell, the BitmeadowGPU programming interface and
Collider, the Go tool that builds and tests them.

> **Use at your own risk.** Bitmeadow is experimental software provided
> without warranty to the fullest extent permitted by applicable law.
> Use may cause system instability, data loss or service interruptions.
> Keep independent backups and evaluate whether Bitmeadow is suitable for
> your use before deployment. See [LICENSE](LICENSE) for the full terms.

## What runs today

- Applications use BitmeadowUI and the Swift application model. The macOS
  host uses AppKit and Metal. Linux applications use the Wayland client
  stack. The Linux build role also targets Android arm64.
- The Linux desktop runs a Wayland compositor with DRM/KMS presentation,
  a separate native shell and supervised services. The shell is a Wayland
  client with typed channels for desktop operations.
- The render stack uses Skia Graphite with Vulkan or Metal. BitmeadowGPU
  supplies math, GPU interfaces, Metal support and profiling. Applications
  provide their own shaders.

[Runtime architecture](docs/architecture/bitmeadow-runtime-architecture.md) maps the
processes and source tree. [Collider](docs/collider/collider-architecture.md)
declares first-party modules and builds frameworks with Swift and Clang.
External Swift applications consume the generated SDK through SwiftPM.
[SDK 0.8.0](https://github.com/bitmeadowhq/bitmeadow-sdk/tree/0.8.0) ships macOS
binary frameworks and Linux sources with native artifacts. See the
[SDK documentation](https://bitmeadowhq.github.io/bitmeadow-sdk/) and
[samples](https://github.com/bitmeadowhq/samples).

## Direction

The Linux compositor and its desktop experience are the intended first
flagship of Bitmeadow. [NuComp](docs/strategy/bitmeadow-brand-architecture.md) is a
working name. The replaceable first-party shell currently uses Swift and
BitmeadowUI. The [shell plan](docs/desktop/shell/nitroui-shell-plan.md) targets React and
TypeScript for most of the shell. NitroUI exposes native BitmeadowUI views,
including specialized Swift components, in one hierarchy per surface. The [product strategy](docs/strategy/bitmeadow-product-strategy.md)
describes a longer-term commercial engine for games and applications built on
the public SDK. The
[launch plan](docs/strategy/compositor-launch-plan.md) evaluates readiness without
changing the engineering sequence.

The [desktop vision](docs/strategy/bitmeadow-desktop-vision.md) sets the goals for
responsiveness, visual coherence, compatibility, memory safety and power.
The [runtime architecture](docs/architecture/bitmeadow-runtime-architecture.md#package-graph)
separates portable contracts, platform adapters and product assembly.
It enforces [direct dependencies](docs/collider/collider-architecture.md#frameworks)
and the [reviewed SDK contract](docs/architecture/system-architecture-qualification.md#baseline-review).

The [execution order](docs/README.md#active-execution-plans) tracks the
remaining domain work. Compare each change with the
[build and reuse checks](docs/collider/collider-build-qualification.md)
and verify the affected consumers. Desktop scheduling follows the
restructuring.

## Toolchains and native SDKs

Each host uses its stock Swift toolchain and C++ standard library.
[Collider’s role configuration](collider/roles.json) declares the Xcode version for
Apple silicon Macs and native packages for x86_64 Linux. Linux builds
on Ubuntu 26.04 or newer with Swift 6.4 and links against Ubuntu 26.04
packages. Linux products and the hosts that build them need a processor of
the [x86-64-v3 level](docs/collider/collider-architecture.md#linux-processor).
The Linux role cross-compiles for Android with the official
Android Swift SDK. [CI](docs/collider/ci-architecture.md) runs on GitHub-hosted
runners.

## Setup and verification

Clone with submodules, then set up Collider once. Setup compares the machine
with its build role in `collider/roles.json`. On macOS that is the declared
Xcode, and a Mac that differs builds what it cannot fetch under its own
toolchain's keys. A Linux x86_64 host installs no toolchain: every build runs
in a root of pinned trees that Collider assembles, so setup checks only that
the host can start one (bubblewrap 0.11 or newer and unprivileged user
namespaces) and reports the packages its editor and its host-run tests read,
which `--install` installs when they are missing:

```sh
git clone --recurse-submodules git@github.com:bitmeadowhq/bitmeadow.git
cd bitmeadow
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

Browse [documentation by domain](docs/README.md#find-a-document) or follow the [execution order](docs/README.md#active-execution-plans).

## License

Copyright (C) 2026 Noesis Reality LLC.

The [compositor](desktop/compositor/NOTICE) and [shell](desktop/shell/NOTICE) are
[GPL-3.0-only](desktop/compositor/LICENSE). This covers `BitmeadowCompositor`,
`BitmeadowShell`, its PAM helper and the original sources in
`desktop/compositor/`, except its `tools/`, and `desktop/shell/`.
Other original code, including the SDK and reusable platform libraries,
is licensed under [Apache-2.0](LICENSE).
Third-party components retain their [own terms](third-party/inventory.json).
