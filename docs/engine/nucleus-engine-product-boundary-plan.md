# Nucleus engine product boundary plan

Status: active. Private planning is established. Complete Phases 1 through 3
in order within [system architecture](../architecture/nucleus-system-architecture-plan.md)
Phase 9. Phase 3 includes [GPU Phase 1](../graphics/nucleus-gpu-plan.md).

## Invariant

The platform owns reusable applications, desktop, GPU and developer
infrastructure. The separate private repository owns engine-specific
implementation, tools, product design and commercial planning. New private
work stays there immediately. Existing shader sources and tests stay here
until Phase 3 replaces all callers together. The current license is the
[root license](../../LICENSE). Moving documents changes no license.

The public platform builds, tests and ships independently. It consumes
no private source, paths, artifacts, credentials or fixtures. External
products use documented SDK interfaces. A capability they need belongs
here only when it serves general applications and has an independent
public consumer. Keep product-specific acceptance tests with the product.

## Phase 1 — Relicense the open tree

The root `LICENSE` becomes the Apache License 2.0, with a `NOTICE`, both naming
Noesis Reality LLC.

- `core/LICENSE-APACHE` and `core/LICENSE-MIT` are deleted.
- The root README's license line and the `license` field of every
  `@nucleus-os` package say `Apache-2.0`.
- `nucleus-os/samples` gains the same license.

The license inventory records every third-party library and vendored file in
the tree with its SPDX identifier and the notice it requires:

- the submodules, prebuilts, and the libraries merged into them;
- the vendored Vulkan headers;
- the Wayland protocol files and their generated code.

`tools/check-hygiene.sh` fails when a submodule, prebuilt, or vendored
third-party file is missing from the inventory. The SDK release carries
`LICENSE`, `NOTICE`, and a third-party notices file generated from the
inventory for every library its binary targets contain; Linux packages carry
the same for what they install.

Gate:

- A local SDK export carries the Apache license, the notice, and notices
  naming every library merged into `NucleusSkia`.
- Removing an inventory entry fails the hygiene check.
- GitHub reports Apache-2.0 for `nucleus-os/nucleus`.

## Phase 2 — Keep copyleft out of what applications link

Applications link the Linux window client statically. Its Wayland targets,
`WaylandProtocolsC`, `WaylandClientC`, and `WaylandClientDispatch`, carry the
KDE blur and app-menu protocols, whose protocol files and generated code are
LGPL-2.1-or-later. Only the compositor implements them. The protocol
generator emits them into compositor-only targets instead, and the client
targets carry only permissively licensed protocols.

The license inventory maps every target to the licenses of the code it
contains. A check fails when a target in the closure of an SDK product
contains code under a copyleft license.

Gate:

- The closures of the SDK's Linux products contain no LGPL or GPL code.
- The compositor's Wayland runtime tests pass, blur and app menus included,
  and so does the window client's conformance fixture.
- Adding a copyleft protocol to a client target fails the check.

## Phase 3 — Split the engine from the platform

Complete the [GPU plan](../graphics/nucleus-gpu-plan.md) Phase 1 as part of this
phase. Preserve the [system architecture](../architecture/nucleus-system-architecture-plan.md)
Phase 9 ownership review. Record the intentional product replacement
against the last published SDK before establishing ABI baselines. Align the SDK skill, public documentation,
consumer fixtures, Collider declarations, CI and agent guide.

- The platform portion of `engine/` moves to `frameworks/gpu/`, and the `NucleusEngine` product becomes
  `NucleusGPU`.
- Its modules are renamed:
  - `EngineMath` becomes `GPUMath`;
  - `EngineGPU` becomes `GPUCore`;
  - `EngineGPUMetal` becomes `GPUMetal`;
  - `EngineProfile` becomes `GPUProfile`;
  - `EngineProfileSmoke` becomes `GPUProfileSmoke`.
- Its profiling switches become `GPU_PROFILE` and `GPU_PIPELINE_STATS`.
- `MetalDevice.ShaderSource.bundled` is deleted: a device's creator names its
  shader library.
- The agent guide's repository map and list of supported external products
  replace `engine/` and `NucleusEngine` with `frameworks/gpu/` and `NucleusGPU`.

Move `EngineShaders`, `EngineShaderTypes` and their tests to the private
consumer with their provenance and notices. Remove engine-specific shader
defaults and replace the SDK's EngineConsumer with a general GPU client
that supplies a shader library. Migrate Cutaway and downstream consumers.
Keep the public samples independent of private products.

Gate on a clean platform build without engine modules, verified staged SDK
interfaces and a standalone GPU consumer. Qualify Cutaway and downstream
shader tests separately against that export. Keep existing published
consumer pins until [frameworks](../frameworks/nucleus-frameworks-plan.md) Phase 7
publishes the replacement. Then update pins with the callers and retest.
Engine delivery stays private.
