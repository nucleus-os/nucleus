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

The [Web application target](../platforms/web/nucleus-web-platform-plan.md)
and any reusable native WebGPU support belong to the platform. Use
independent shaders, fonts and scenes in the public trials. Include
redistributed Wasm runtimes, generated JS glue, ports, codecs and assets
in the dependency and license inventory. No engine export work gates
a portable application.

## Phase 1 — Relicense the open tree

Before changing the license of either repository, review the provenance of
all first-party contributions to `nucleus-os/nucleus` and `nucleus-os/samples`.
Record the basis for Noesis Reality LLC's right to release each contribution
under Apache 2.0, including any necessary permissions from rights holders.
Use the inventory below to verify that each distribution satisfies the
applicable third-party license and notice obligations. Preserve third-party
licenses. Resolve any gaps in rights or compliance before relicensing.

Once the review passes, use the unmodified Apache License 2.0 as the root
`LICENSE` and name Noesis Reality LLC in `NOTICE`.

- `core/LICENSE-APACHE` and `core/LICENSE-MIT` are deleted.
- The root README's license line and the `license` field of every
  `@nucleus-os` package say `Apache-2.0`. Keep the README's prominent
  warranty disclaimer linked to the root license.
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

Display a prominent warranty disclaimer in SDK release documentation,
Linux package descriptions, download pages and installation instructions.
Show it before the download link or the first installation command.
State that users assume the risks of use and that Nucleus comes without
warranty to the extent permitted by law. Point to the full license for
the warranty and liability terms. Identify experimental builds and warn
users about system instability, data loss and service interruptions.

Gate:

- The rights review covers both repositories and records no unresolved
  permissions or third-party obligations.
- Inspect the SDK export and Linux packages for the license and notices.
  Verify that the disclaimer is visible in each distribution channel
  and that its license reference resolves to the terms for that release.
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

Keep application launch policy in [runtime assembly](../graphics/graphics-backend-architecture-plan.md).
The public GPU layer owns device and queue operations and privileged
native integrations with explicit lifetimes. The consumer owns required
features, shaders and content. Preserve advanced capabilities on eligible
devices. Test unsupported requests, cross-device rejection and retirement
with independent fixtures. No engine code or restricted SDK enters the
application dependency closure.

Complete the [GPU plan](../graphics/nucleus-gpu-plan.md) Phase 1 as part of this
phase. Preserve the [system architecture](../architecture/nucleus-system-architecture-plan.md)
Phase 9 ownership review. Record the intentional product replacement
against the last published SDK before establishing ABI baselines. Align the SDK skill, public documentation,
consumer fixtures, Collider declarations, CI and agent guide.

- Follow the [target repository](../architecture/nucleus-system-architecture-plan.md#target-repository).
  Move general GPU contracts, math and profiling to `frameworks/gpu/`,
  the Metal implementation to `backends/` and the `NucleusGPU` facade
  that replaces `NucleusEngine` to `products/`. Keep tests with their owners.
- Its modules are renamed:
  - `EngineMath` becomes `GPUMath`;
  - `EngineGPU` becomes `GPUCore`;
  - `EngineGPUMetal` becomes `GPUMetal`;
  - `EngineProfile` becomes `GPUProfile`;
  - `EngineProfileSmoke` becomes `GPUProfileSmoke`.
- Its profiling switches become `GPU_PROFILE` and `GPU_PIPELINE_STATS`.
- `MetalDevice.ShaderSource.bundled` is deleted: a device's creator names its
  shader library.
- Update the agent guide's repository map for each owner and replace
  `NucleusEngine` with `NucleusGPU` in the supported external products.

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
