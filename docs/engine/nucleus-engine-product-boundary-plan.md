# Nucleus engine product boundary plan

Status: active. Phases 1 and 2 are complete. Phase 3 continues within [system architecture](../architecture/nucleus-system-architecture-plan.md)
Phase 9. Phase 3 includes [GPU Phase 1](../graphics/nucleus-gpu-plan.md).

## Invariant

The platform owns reusable applications, desktop, GPU and developer
infrastructure. The separate private repository owns engine-specific
implementation, tools, product design and commercial planning. New private
work stays there immediately. Existing shader sources and tests stay here
until Phase 3 replaces all callers together. The [platform](../../LICENSE) and samples use Apache-2.0. The
[compositor](../../compositor/NOTICE) and [shell](../../shell/NOTICE)
use GPL-3.0-only. Keep both products out of SDK dependency closures.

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

The first-party review covered all 1,674 commits through `08ed6c60`
and all three samples commits through `d8ec6a7`. The author names
Madeline, Maddy and Maddy Lane identify one contributor. Co-author
trailers identify Claude assistance. Madeline Lane, the sole member of
Noesis Reality LLC, confirmed authority for both repositories, including
Cutaway's original OpenGL work and its port, and authorized Apache 2.0
for original contributions. Cutaway's [resource record](https://github.com/nucleus-os/samples/blob/5e4c803/cutaway/Sources/CutawayScene/resources/SOURCES)
retains the CC0 origins of the textures and base mesh. The change
preserves third-party terms and does not alter earlier distributions.

Revision `d425d750` applied Apache-2.0 to all original sources.
The owner subsequently specified GPL-3.0-only for both desktop products.
This applies to NucleusCompositor, NucleusShell, the shell PAM helper
and original code in `compositor/compositor/`, `compositor/compositor-core/`
and `shell/`. Prior grants remain in place. Shared frameworks, client
bindings and session infrastructure retain their separate terms.

The [inventory](../../third-party/inventory.json) ties the four gitlinks,
Skia dependencies and merged archives, Swift packages, Vulkan files,
Wayland protocols and generated bindings to upstream terms. Preserve
the complete [notice texts](../../third-party/notices/) at the pinned
revisions. `tools/check-hygiene.sh licenses` compares the inventory to
the checkout and the three Skia configurations. Its negative control
removes Expat and requires a diagnostic. The SDK and each Linux
development prefix install the root license, notice and collected
third-party notices. Each desktop prefix also installs its own GPLv3
text and product notice. Keep the warranty disclaimer before downloads and
installation instructions.

GitHub identified both root licenses as Apache-2.0. The Linux SDK
consumer and release check passed. The staged SDK, compositor and shell
archives contained the root license, notice and collected terms. [Linux distribution](../distribution/linux-package-distribution-and-update-plan.md)
owns inspection of native packages and download pages when those
channels exist. No package manager artifact is produced today.

## Phase 2 — Keep copyleft out of what applications link

The Linux client links statically. The [Wayland generator](../desktop/wayland/swift-wayland-architecture.md#generated-surface)
keeps the KDE blur and app-menu protocols under LGPL-2.1-or-later in
server dispatch. Only the compositor prefix includes their notices.

The SDK checks target licenses over each product's dependency closure.
The hygiene check also covers the Linux desktop and session products.
Both reject unreviewed terms. The negative controls select KDE blur in
each client target and introduce server dispatch, compositor policy,
shell UI and the PAM helper as SDK dependencies.

The Linux and macOS SDK closure checks passed. The staged Linux SDK
excluded both desktop licenses and the KDE terms. Each installed prefix
contained its product license and notice. All 271 compositor Wayland tests
passed, including blur and independent app-menu dispatch. The desktop
does not advertise app menus. Client loopback, window input, pasteboard
and Linux host integration passed with the reduced protocol set.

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
