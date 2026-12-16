# NucleusUI graphics effects

Status: active. Phase 6 is qualifying external delivery in [Web Phase 6](../platforms/web/nucleus-web-platform-plan.md#phase-6--deliver-the-web-sdk).
The [Landscape trial](../platforms/web/browser-graphite-trial.md#normal-browser-acceptance)
is the comparison point. Keep the native execution and visual primitives
sequences independent.

## Invariant

An external Swift application imports Nucleus and owns its art. The
framework records immutable effects in local coordinates. The resource
host resolves identity and lifetime. Each renderer owns compilation,
caches and device recovery. Preserve the [graphics contract](../frameworks/ui/nucleus-ui-graphics-contract.md)
and the [native SDK baseline](../architecture/system-architecture-qualification.md#baseline-review).
Run each phase after the previous gate.

## Phase 1 — Define the drawing contract

The [contract](../frameworks/ui/nucleus-ui-graphics-contract.md#procedural-paint-and-backdrop-sampling)
defines local arguments, lifetime and neighborhood sampling. The trial
requires five floats for terrain and a circular within-window blur.

## Phase 2 — Record procedural shading

Shader binds ordered arguments and local bounds. Paint registration
resolves recording-local indices. Native paint and raster tests cover
uniform changes, retirement and rejected programs.

## Phase 3 — Deliver shader resources

SwiftPM copies the application's SkSL. The browser builder checks text
resources and exposes them through WebResources. The external Landscape
package compiled without special flags or generated Swift source.

## Phase 4 — Compose a clear backdrop

BackdropView clips a Gaussian to rounded bounds. Frame planning tests
check the sampling halo. Reduce Transparency selects a solid surface.
Semantic materials retain their own composition path.

## Phase 5 — Qualify Web rendering

Shared Web paint replay executes both effects on the GPU. The retained
trial passed Chromium comparisons against the original and four native
Skia captures. The external application passed resize and scene changes.
After forced device loss the replacement device submitted an identical
paused frame.

## Phase 6 — Run Landscape externally

The [external package](https://github.com/nucleus-os/samples/tree/main/landscape)
uses window fullscreen requests and frame callbacks.
The [preview 2 replay](../platforms/web/web-platform-qualification.md#web-090-preview-2)
passed input, fullscreen and recovery. The published download reproduced
the site byte for byte and passed normal Wayland Chrome. Staged Linux and
macOS SDK builds linked the package. Qualify native input, accessibility and visual parity
against a published native version before enabling native delivery.

## Phase 7 — Retire the private application

The private NucleusUI build, injected paint extension and special blur
executor are gone. The SDK closure and fixture invalidation checks pass.
After native qualification, reduce the instrumented Landscape scene to
focused fixtures. Preserve the original GPU fault reproduction and the
18 Chromium and four native comparisons until replacements cover them.
Move repeatable evidence to qualification and retire this plan.
