# Hosted CI hardware qualification

Status: active. Phase 9 remains.
The [CI architecture](ci-architecture.md) owns hosted execution, trust
and lane assignment. Keep the phase numbers used by downstream gates.

## Invariant

Bind physical observations to the exact verified products. Keep hardware
qualification independent of hosted execution and release credentials.

For [Web qualification](../platforms/web/web-platform-qualification.md#application-and-delivery)
bind the application, loader, assets and shaders together. Record the
browser engine, adapter and driver, display scale, input method, assistive
technology and origin policy. Distinguish a software adapter and a
headless run from a displayed hardware frame. Keep unavailable cases open.

When the [Windows role](../platforms/windows/windows-vulkan-app-host-plan.md#linux-development-checks)
lands, record builder and runner independently. A Linux-built Windows
executable tested on Windows supplies cross-toolchain evidence. A Proton
run supplies compatibility evidence only. Keep native Windows GPU,
interactive and installation checks bound to the native release artifacts.

## Phase 1 — Probe runner capabilities

Complete. Hosted probe 47915667190 established that the standard macOS
runner's paravirtual Metal device lacks the required Apple GPU families.
The Linux runner could load vkms but had no physical GPU render node.
Repeat the capability probe before changing these assignments. Require
a probe of any larger label before adopting it.

## Phases 2 through 6 — Hosted execution

Superseded by Collider. The [CI architecture](ci-architecture.md) describes
hosted execution. The [build qualification](collider-build-qualification.md)
holds its evidence and its [open checks](collider-build-qualification.md#open).

## Phase 7 — Retire owned builder state

Complete. The M2 account, group and service checks verified removal of
dedicated builder state. Hardware qualification remains developer-run.

## Phase 8 — Check unchanged sweeps

Superseded by Collider. [Hosted job selection](collider-build-qualification.md#hosted-job-selection)
records the unchanged and leaf-change runs, and the
[sweep](collider-build-qualification.md#mac-link-relocation) repeats every
stored product. Framework caching follows the [native framework architecture](../frameworks/native-framework-architecture.md).

## Phase 9: Qualify Hardware by Hand

Every lane declares the hardware it needs: a physical GPU, a DRM primary node,
a physical Apple GPU family absent from the hosted probe, or a benchmark host. `collider test`
runs such a lane on a development machine against a protected-main revision's
fetched products and records a qualification bound to their digests. Collider
runs the lanes today, and each declares its hardware. The qualification
record lands with this phase. Linux
product delivery and Windows delivery consume these records when they resume.

Physical DRM and session qualification has a single owner: Phase 3 of the
[Wayland compositor residual qualification plan](../desktop/wayland/wayland-compositor-residual-qualification-plan.md#phase-3--qualify-physical-drm-behavior)
holds the procedure and the scenarios other plans register. This phase
supplies the mechanism its hand record uses.

Gate: on the Linux machine, the physical `gpu-drm` lane passes, including
`gpuDRM_externalFramesImportAndReleaseInOrder` and the DRM fixture that
composites imported GBM frames between sibling layers, against main's fetched
products, which completes the Linux gate of
[external GPU content](../platforms/macos/macos-metal-app-host-plan.md#phase-5--composite-external-gpu-content). On the M2, `collider test 'apple-gpu.*'` passes against main's macOS
products.
Both records name the products' digests.

## Explicit Non-Goals

The [Linux environment](collider-architecture.md#linux-environment) owns
the pinned Ubuntu archive packages and upstream archives every Linux
action builds with, in bubblewrap roots on the runner itself. Hardware
qualification stays on the native host.

- Do not run any CI job on a self-hosted runner, including a hardware lane.
- Do not keep a persistent workspace, incremental build tree, or machine store
  for CI, or let the Actions cache decide whether a task is current.
- Do not run containers on macOS, or build in a container on Linux.
- Do not supply an Xcode, a builder image, or a package snapshot the runner
  image or the Ubuntu archive does not provide.
- Do not let a pull request address a larger runner or write the product store.
