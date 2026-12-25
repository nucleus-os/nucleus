# SDK candidate consumption

Status: active. Discovery and CLI overrides are implemented. Local
archive builds passed on Linux, Windows via Proton, Web and Android.
[PR 12](https://github.com/nucleus-os/nucleus/actions/runs/51681488200)
qualified Linux, Windows and Web. The CLI built Linux and refused failed
Android, and reopened the tested merge after branch deletion. [Protected main](https://github.com/nucleus-os/nucleus/actions/runs/51686652545)
passed all five targets. CLI v0.0.5 exposed a Windows lock path failure
in the samples matrix. Native Windows requalification remains open.

## Goal

Build and run an existing application against the SDK produced for a
specific Nucleus revision with the standalone CLI. Keep its published
dependency, source tree and normal build usable throughout. Require no
Nucleus checkout, Collider installation, SDK tag or release. Support every
application in the CLI's existing target and package model, including all
six samples. Keep project generation independent.

A candidate is a temporary development input. It records what CI actually
tested for each platform. It grants no [release qualification](../collider/ci-architecture.md#release-qualification),
promotion, publication or deployment authority. Permanent sharing still
uses the SDK repository. The [role execution plan](../collider/ci-role-execution-plan.md)
can change runner placement and reproduction timing without changing how
applications identify a candidate.

## Application workflow

Run these commands in the application package.

```sh
nucleus run --sdk main
nucleus build --platform linux --sdk a70fe3636
nucleus run --platform web --sdk pr:123 --trust-sdk run:123456/1
nucleus run --platform windows --proton --sdk main
nucleus sdk use main
nucleus sdk status --json
nucleus doctor --platform android
nucleus run --platform android --check
nucleus sdk reset
```

An explicit `--sdk` applies to one invocation of `doctor`, `build` or
`run`. Otherwise use the application-local selection from `sdk use`,
then the normal SwiftPM selection when no override exists. A selected
candidate that cannot be used fails with a diagnostic. Never silently
fall back to a published SDK or another revision. Plain SwiftPM and Xcode
continue to see the project's original dependency.

## Phase 1 — Produce a discoverable candidate from existing CI results

The Linux fixture built the retained 0.0.13 assembly against an exact
1.2.3 requirement with Git limited to local files and the HTTPS proxy
closed. A private Swift 6.4 manifest evaluates the original declaration
and changes its direct SDK dependency to a local package before resolution.
The staged SDK uses verified local ZIP targets for the XCFramework and
Slang tool. This avoids SwiftPM download locks that include both the full
cache path and the URL and exceed the native Windows path limit.
The original manifest remains unchanged. SwiftPM may rewrite the scratch
lock, so keep both resolution and build state outside the application.

The join publishes a small `sdk-candidate-ATTEMPT` index after SwiftPM
resolution. A retry binds the same run's earlier verdict explicitly.
Main references signed products. A PR can reuse a protected package or
refer to its run's existing handoff by key. Neither path duplicates
package uploads. The index expires after 14 days.

Trace [platform packaging](../../collider/internal/release/task.go),
the [verification workflow](../../.github/workflows/ci.yml) and the
[joined consumer](../../collider/internal/fixture/joined_test.go). The
current pull request `joined` artifact contains a complete archive and
expires after 14 days. Protected pushes keep products in the store.
Neither is a general, per-platform CLI download contract.

Before fixing the download format, try a retained archive with a disposable
Linux app pinned to a different exact version. Use isolated SwiftPM state
and exercise the app's original manifest. Record how to substitute the
dependency, which assets SwiftPM reads and whether it tries to fetch the
published SDK. Require a successful build with unchanged application pins
and no access to release assets. Use this result to define the minimum
package metadata and downloads for one target.

1. Define a read-only index per completed verification attempt. Bind the
   repository, workflow, event, run ID and attempt, actual checkout SHA,
   PR number, head and base where applicable, and each target's verdict
   to the package, descriptor, required toolchain and artifact digests.
   Include the CLI compatibility requirements and expiry. Identify reused
   products through the current plan's verified keys and output digests.
   Their producing revision can differ from the tested revision.
2. Expose only packages with successful required checks, staged consumer
   evidence and assembly validation for that revision. Record missing,
   untested and failed targets explicitly. A missing Mac must leave an
   independently verified Linux package usable. Reject incomplete attempts
   and superseded evidence. Define how a retry inherits successful jobs
   from the same run without mixing unrelated artifacts.
3. Use existing package outputs and assembly logic. Provide the small
   package metadata and separately retrievable target assets. Measure
   transfer and storage for a warm push and a cold build before deciding
   what to retain. Reuse verified store content on main. Keep PR outputs
   attempt-scoped with bounded retention. Account for store cleanup,
   authentication and download limits. Never add a build runner solely
   to recompile or duplicate an available SDK.
4. Publish discovery information through the existing trusted CI path
   for protected pushes. Verify the index against its producer and source
   revision. Bind PR downloads to GitHub's run and artifact identities.
   Treat the contents of a PR index and its checksums as untrusted.
   Do not give PR code access to signing or publication credentials.

**Gate.** From outside the repository, enumerate and fetch one target for
a protected build and a PR, including a cache-only build and a partial
platform result. Verify the exact downloaded bytes against the assembly
inputs. Reject a substituted asset, stale retry, mismatched revision and
expired artifact. Preserve the existing preview workflow and release gates.
Record the oldest supported run and how to diagnose historical commits
without retained artifacts.

## Phase 2 — Resolve and verify one immutable selection

Implement one Go resolver shared by the CLI commands. Keep GitHub access,
candidate identity, artifact verification and local state separate from
platform adapters. Reuse Collider's package readers and validators where
they operate on data. The installed CLI must work without repository
paths, Git credentials for the monorepo or a local Go toolchain.

| Selector | Resolution |
| --- | --- |
| `main` | Newest tested protected main candidate. Show its SHA and any newer pending or failed revision. |
| Full or unique abbreviated SHA | Exactly that tested checkout. For a PR head, identify the tested merge and base. Reject ambiguity and list the matching runs. |
| `pr:123` | The current PR head's tested merge. Refuse a stale head. Show the head, base and actual tested merge SHA. |
| `run:ID/ATTEMPT` | Reopen the same retained result for automation, retries and comparisons, including a historical PR merge. |
| `file:PATH` | Open a local SDK archive produced by Collider. Record its digest and local origin. Require the same package checks. |

Resolve a moving selector once before a command or matrix starts.
`sdk use` persists the resolved identity outside the checkout, scoped
to the canonical package root and worktree. Repeating `use` explicitly
refreshes it. `status` reports the original pin, requested selector,
effective revision, run, trust, available targets and cache state.
`reset` removes only this project's override. CI takes an explicit
selection and ignores workstation state.

Before executing a manifest, plugin, installer, build script or binary,
show the origin and require explicit trust for PR and local code. Bind
consent to the immutable identity. A moving PR needs fresh consent after
an update. Ordinary provisioning consent cannot grant that trust.
Noninteractive use must fail closed without an explicit trusted digest
or run selection and authorization. Document fork support separately from
permanent preview eligibility. Never pass download credentials to SDK code.

Verify archive sizes, digests and safe extraction paths before installation.
Partition writable state by trust origin, identity, target and toolchain.
Use atomic installs, bounded eviction and concurrent download coordination.
Revalidate cached files. Support offline reuse of complete verified
selections. Report a missing local asset or expired remote input precisely.
Expose stable JSON results and exit statuses for agents. Distinguish
authentication, missing evidence, incompatibility, trust and corruption.

**Gate.** Exercise every selector, two worktrees, two simultaneous builds,
an interrupted download, PR force-push, offline restart, cache corruption
and reset. A project with no override follows the published path unchanged.
No candidate bytes enter the published version cache.

## Phase 3 — Keep application pins intact on desktop

Linux and macOS passed the exact-pin fixture. The offline range fixture
ran a tagged dependency, two local candidates exposing a new API and the
original tag again. It checked the linked values and unrelated pin and
compared the original lockfile byte for byte.

Use the Phase 1 Linux prototype in the CLI. Reuse
[SDK staging](../../collider/internal/sdkrepo/stage.go)
and the native launch paths. The joined fixture selects a synthetic version
in a disposable consumer. A real application can require an exact release.
Use the isolated editable dependency or equivalent staged package verified
against that unchanged requirement. A mirror alone cannot satisfy an
incompatible exact pin.

Keep resolution, checkout, build, plugin, fingerprint and artifact state
private to the candidate. Preserve the package's current sources, including
uncommitted edits, resources, shader inputs, other dependency pins and
supported relative paths. Never impersonate the released revision,
retag candidate bytes as a real version, edit user mirrors or replace an
application lockfile. Diagnose unsupported package layouts before building.
Keep incremental builds useful when only application sources change.

Carry the same identity through macOS, native Windows and Windows via
Proton. Verify the selected binaries and runtime libraries reach the
launched application. Include Vulkan and D3D12 selection, existing
first-frame diagnostics and PNG capture. Identify the effective SDK in
build and launch reports.

**Gate.** Alternate the published pin, two distinct candidates and the
published pin again in one unchanged app. Prove the loaded implementation
changes with an observable fixture behavior. Exercise a candidate-only
API in a separate fixture. Check exact and range requirements, SwiftPM
resolution and an unrelated pinned dependency. Compare the app manifest,
lockfile, global SwiftPM configuration and ordinary build before and after
success, cancellation and failure. Validate native host builds separately
from Proton execution and physical display evidence.

## Phase 4 — Carry the selection through Android and Web

Pass the verified SDK selection into [Android resolution](../../collider/internal/nucleusbuild/resolve.go)
and the [Web builder](../../collider/internal/nucleusbuild/web.go).
Keep the published lockfile checks on the default path. Use the candidate
package's own descriptors, archives, compatibility checks and resolved
identity throughout the override path. Update the packaged Web builder
and CLI together. Reject older builders that cannot verify candidates
with an actionable compatibility diagnostic.

Verify Android's native libraries, AAR, resources, toolchain pins and APK
as a unit. Check Web's builder, Wasm, JavaScript and resources together.
Partition generated output so returning to a release cannot reuse stale
candidate files. Reject conflicts between explicit archive inputs and
the selected candidate. Keep device and license consent separate.

**Gate.** Build and run a minimal external consumer with the standalone
CLI from cold and warm caches. Verify Android launch and recreation and
Web startup, interaction and capture. Swap descriptors or assets between
revisions and require failure before execution. Prove a missing target
cannot borrow a different build's package.

## Phase 5 — Qualify real applications independently

Keep monorepo tests on minimal staged fixtures. Add a manual candidate
workflow in [samples](https://github.com/nucleus-os/samples) using the
published CLI. Resolve once and pass the immutable identity to every
matrix entry. Exercise all six applications on Linux, macOS, Windows,
Android and Web, with a separate Proton check for each graphics backend.
Report build, launch, interaction and capture evidence separately.
Name unavailable hardware and missing targets. A partial run cannot
claim all-platform coverage.

Use isolated, read-only runners for untrusted candidates, with no
deployment credentials, persistent trusted cache writes or publication
steps. Keep default sample pins, SDK release triggers and public Web
deployments on the published path. No sample checkout becomes an input
to Nucleus CI. Record the CLI version, sample revision, candidate
identity and per-target results in the workflow summary.

**Gate.** Demonstrate a main build, a PR build and a return to the
published SDK without editing pins, publishing a preview or changing
the deployed site. Include an ordinary application outside samples.
Update the CLI reference and help, SDK skill, distribution contract
and samples instructions as their behavior lands. Move repeatable
checks to qualification, reconcile the index and retire this plan.
