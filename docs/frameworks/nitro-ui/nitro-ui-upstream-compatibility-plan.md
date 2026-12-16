# NitroUI upstream compatibility plan

Status: active. Phase 1 opens [platform Phase 1](nitro-ui-platform-plan.md).
Phase 2 lands with platform Phase 3. Phase 3 completes with platform
Phase 9. Phase 4 lands with [SDK Phase 4](nitro-ui-sdk-plan.md).

## Invariant

Maintain one reproducible platform port. Identify each difference from
upstream, its consumer and the behavior that justifies keeping it.
Preserve upstream application semantics wherever the host supports them.
Keep desktop policy, shell authority and private consumers outside the
portable renderer.

The review reference is [Margelo NitroUI 069a53a](https://github.com/margelo/nitro-ui/tree/069a53a5bb62a13b3ad681419e7ad5a87550131a).
It informs the design. Select and verify the actual build pin with the
toolchain and dependency set used at implementation.

## Phase 1 — Reproduce the dependency set

Record the upstream release and immutable revision for each fork, its
base, the Nucleus changes and the upstream lockfile. Resolve the compatible
Nitro core and Nitrogen, renderer and React reconciler, layout headers,
FFI generator, Hermes compilers and runtime, bundler and Worklets. Record
the default Starlight provider and its Lynx revision separately for the
[native layout comparisons](../ui/native-layout-plan.md). Include generated
outputs, patches, target and compiler settings in the relevant Collider
identities. Acquire inputs on the host.

Record each modification by owning package, affected interfaces, consumer,
reason, upstream disposition, behavioral fixture and removal condition.
Separate generated differences from authored changes. Classify every
proposed extension before changing the spec.

| Contract | Placement |
| --- | --- |
| Behavior common to all supported hosts | Portable spec with consistent semantics and conformance cases |
| Device-dependent input or desktop behavior | Discoverable capability with defined absence and supported-host tests |
| Nucleus window services or product integration | SDK module or owning application adapter |
| Layout handle validation and ownership | Narrow host adapter with generated FFI tests |

Gate on reproducible source acquisition and layout generation for both
build roles. Reconcile the selected revision against the review reference
and revise subsequent phases for changed APIs before implementing them.

## Phase 2 — Compare observable behavior

Use the upstream harness and shared application fixtures. Compare upstream
reference results from supported hosts with macOS and Linux Nucleus hosts
under matched logical sizes, fonts, scale, locale and input. Record the
reference revision, host and comparison tolerance. Require exact identity,
ordering and callback counts. Document platform-specific text metrics,
rounding and capabilities. Mark unavailable reference results explicitly.

Exercise component construction, prop reset, child order, text handling,
measurement, visibility, reparenting, portal sizing, application registration
and teardown. Include the [native integration](nitro-ui-native-integration-plan.md)
ownership cases. Run equivalent Swift and React scenarios against the same
NucleusUI implementation to separate native defects from adapter defects.
Complete [native layout Phase 6](../ui/native-layout-plan.md) here.

Gate on repeatable results and an explanation for every observed difference.
An existing upstream limitation cannot waive a Nucleus safety requirement.

## Phase 3 — Qualify upgrades before adoption

Extend the suite as platform features land. Cover focus, gesture relations,
accessibility, collection reuse, networking, debugger pause, Fast Refresh,
worker isolation and Static Hermes release execution. Run old and candidate
pins in separate qualification inputs with the same workloads. Replay
layout edits against each pin's reference provider and the Swift engine.
Compare generated signatures, public imports, startup, frame tails,
idle CPU, heap and native resource retention. Apply existing performance
and safety gates.

Run affected fixtures on every change and a recurring candidate check
against upstream updates. Keep the selected pin unchanged until the
candidate passes. Report the first failing component and preserve a minimal
reproduction. Never let an unreviewed upstream change enter a release build.

Gate on an exercised upgrade rehearsal, including rejection of an incompatible
generated interface and successful clean and cached builds of the accepted
set. Check that a generator or ABI input change invalidates its consumers.

## Phase 4 — Verify distribution and retain the checks

Build the third-party sample with the staged Swift and npm payloads.
Verify a single compatible runtime and renderer, aliases, spec generation,
native embedding and release bundling. Recheck the published artifacts.
Record the upstream distance, outstanding authored changes, affected
packages, upstream submissions, missing coverage and measured regressions.
Use these counts for review. Behavioral evidence decides acceptance.

When upstream supports a required capability, remove the local change,
update callers and rerun the suite. Remove obsolete aliases and generated
artifacts together. Move recurring checks to the [CI architecture](../../collider/ci-architecture.md)
and pin maintenance to [Collider architecture](../../collider/collider-architecture.md).
Gate on the published consumer passing on both roles and a documented
owner for every remaining difference.
