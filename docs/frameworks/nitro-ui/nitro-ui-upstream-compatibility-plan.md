# NitroUI upstream compatibility plan

Status: active. Phase 1 selected the upstream sources and reproduced
layout generation on both roles for [platform Phase 1](nitro-ui-platform-plan.md).
Phase 2 lands with platform Phase 3. Phase 3 covers the core packages
in platform Phase 4 and completes with the full set in platform Phase 10.
Phase 4 lands with [SDK Phase 9](nitro-ui-sdk-plan.md).

## Invariant

Maintain one reproducible platform port. Identify each difference from
upstream, its consumer and the behavior that justifies keeping it.
Preserve upstream application semantics wherever the host supports them.
Keep desktop policy, shell authority and private consumers outside the
portable renderer.

The selected platform base is [NitroUI 0.6.1](https://github.com/margelo/nitro-ui/releases/tag/v0.6.1)
at [069a53a](https://github.com/margelo/nitro-ui/tree/069a53a5bb62a13b3ad681419e7ad5a87550131a).
It matches the review revision. Keep changes to the dependency set and
the comparisons that validate them together.

## Phase 1 — Reproduce the dependency set

Use the [workspace lockfile](https://github.com/margelo/nitro-ui/blob/069a53a5bb62a13b3ad681419e7ad5a87550131a/bun.lock)
with SHA-256 `2f85b665f0c7f517840e0d29dbf5c1ac1e404c4f82f3753b01e4d27d09f633e3`.
Acquire sources on the host. Include generated outputs, patches, target
and compiler settings in the relevant Collider identities.

| Input | Selected base |
| --- | --- |
| Nitro core and Nitrogen | Both use [d4793c40b8b8](https://github.com/margelo/nitro/commit/d4793c40b8b84b5307b8270742b59377f6dea901), version `1.0.0-alpha.nightly.137.gd4793c40b8b8`. |
| Renderer | [nitro-ui-renderer 0.6.1](https://github.com/margelo/nitro-ui/blob/069a53a5bb62a13b3ad681419e7ad5a87550131a/packages/nitro-ui-renderer/package.json), React 19.3.0, react-reconciler 0.34.0 and scheduler 0.28.0. |
| Bundler | [nitro-ui-bundler 0.6.1](https://github.com/margelo/nitro-ui/blob/069a53a5bb62a13b3ad681419e7ad5a87550131a/packages/bundler/package.json), Rolldown 1.3.4 and oxc-transform-react 0.156.0. |
| Layout and FFI | The same workspace supplies nitro-ui-layout, nitro-ffigen and both providers. The [native controls](../ui/native-layout-qualification.md#run-the-controls) pin Lynx and Yoga to their respective gitlinks. |
| Hermes | [563b73fc8684](https://github.com/facebook/hermes/tree/563b73fc868409b3b59ca77278b9fad963e507aa) for the VM and both compilers. The [upstream compiler packages](https://registry.npmjs.org/nitro-hermes/0.6.1) identify the host build with suffix `bd8fa4c217e528a82`. |
| Worklets | Use [worklets-0.14.2](https://github.com/software-mansion/react-native-reanimated/tree/6c7e2200c53eee9a018fd3f66ff0885a81b81b25/packages/react-native-worklets) as the base for the separate host port. NitroUI's lockfile omits Worklets. Its upstream package requires React Native and Metro. Verify the Bitmeadow installation entry point and Rolldown plugin in [platform Phase 9](nitro-ui-platform-plan.md#phase-9--run-javascript-off-the-main-actor-with-worklets). |

The layout controls build upstream source directly. Bitmeadow adds an
external driver and forces the missing `stdint.h` include for the Lynx
Linux build. Drop that compile flag when the pinned headers build on their
own. No upstream source or generated binding has a local patch.

Record each modification by owning package, affected interfaces, consumer,
reason, upstream disposition, behavioral fixture and removal condition.
Separate generated differences from authored changes. Classify every
proposed extension before changing the spec.

| Contract | Placement |
| --- | --- |
| Behavior common to all supported hosts | Portable spec with consistent semantics and conformance cases |
| Device-dependent input or desktop behavior | Discoverable capability with defined absence and supported-host tests |
| Bitmeadow window services or product integration | SDK module or owning application adapter |
| Layout handle validation and ownership | Narrow host adapter with generated FFI tests |

**Gate passed for the platform base.** On 2026-12-16 the
[binding check](../../../collider/internal/layoutbench/reference/bindings.go)
verified the lockfile and regenerated the two declarations, TypeScript
wrapper, adapter header and Static Hermes C unit byte for byte on Linux
and macOS. Both generated archives had SHA-256
`991a7322091d98f28b78f76b369548314a8548135aabba85e7e11cdb2f28261d`.
The release introduced no changes from the layout review. Runtime
execution and the ports of the other components retain their platform gates.

## Phase 2 — Compare observable behavior

Use the upstream harness and shared application fixtures. Compare upstream
reference results from supported hosts with macOS and Linux Bitmeadow hosts
under matched logical sizes, fonts, scale, locale and input. Record the
reference revision, host and comparison tolerance. Require exact identity,
ordering and callback counts. Document platform-specific text metrics,
rounding and capabilities. Mark unavailable reference results explicitly.

Exercise component construction, prop reset, child order, text handling,
measurement, visibility, reparenting, portal sizing, application registration
and teardown. Include the [native integration](nitro-ui-native-integration-plan.md)
ownership cases. Run equivalent Swift and React scenarios against the same
BitmeadowUI implementation to separate native defects from adapter defects.
Complete [native layout Phase 6](../ui/native-layout-plan.md) here.

Gate on repeatable results and an explanation for every observed difference.
An existing upstream limitation cannot waive a Bitmeadow safety requirement.

## Phase 3 — Qualify upgrades before adoption

Before [core SDK delivery](nitro-ui-sdk-plan.md#phase-3--publish-the-platform-with-the-sdk),
exercise the upgrade and rejection cases below for the renderer, layout
bindings, Nitro, Hermes and bundler. Include the [native release workload](nitro-ui-native-qualification.md).
Keep each unsupported package out of the consumer's dependency graph.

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

Repeat the core consumer checks with the expanded Swift and npm payloads.
Build the third-party sample independently.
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
