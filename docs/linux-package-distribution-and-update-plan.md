# Linux Package Distribution and Update Plan

Status: deferred until Nucleus is distributed to Linux users. Phase 9 is the
exception: it follows Phase 2 of the
[hosted CI plan](hosted-ci-plan.md).

## Invariant

Collider builds, tests, stages private development generations, and produces
Linux package and repository artifacts. Collider never installs, upgrades,
rolls back, or removes the Nucleus product on a user system.

Nucleus supports x86_64 Linux on systemd distributions with glibc 2.43 or
newer, under the Linux ABI contract in the
[runtime architecture](nucleus-runtime-architecture.md). Ubuntu 26.04 LTS is the
baseline and the release checked on real hardware; Fedora and Arch are checked
in hosted CI containers. APT, DNF, and pacman are the only
authorities that install, activate, upgrade,
roll back, or remove system-owned Nucleus files and optional capabilities.
Nucleus does not ship a parallel installer, generation store, updater,
background package client, or distribution-independent replacement for the
host package manager.

Every distribution package consumes the same immutable x86_64 Nucleus runtime
payload. Distribution adapters add dependency metadata and native host
integration; they do not rebuild, patch, or select a different runtime.
Repository metadata is published atomically, package versions are immutable,
and ordinary system upgrades keep Nucleus current after one explicit repository
enrollment.

`https://packages.nucleus-os.org` is the repository and trust origin. A
Cloudflare Worker serves that origin from
[strongly consistent R2](https://developers.cloudflare.com/r2/reference/consistency/)
repository snapshots and routes package-object requests. Immutable GitHub
Releases in `nucleus-os/nucleus` are the initial package-object backend. Release
automation uploads complete native package objects there before repository
metadata can reference them. Repository and package signatures authenticate
content independently of its download location; GitHub release attestations
are supplemental provenance, not a replacement for package-manager
verification.

## Product and Tool Boundaries

The Linux x86_64 [build role](collider-architecture.md#build-roles) builds the
Linux runtime and its package cohort on hosted runners and publishes them to
the product store. Signing and publication run on hosted runners in protected
environments under the [hosted CI plan](hosted-ci-plan.md); no owned machine
signs or publishes. No build role models a Linux installation prefix as a
product deployment.

The boundaries are:

- `collider build` produces immutable architecture artifacts;
- `collider run` builds or reuses a checkout-private development generation on
  the developer's Linux machine, from its own checkout;
- `collider package` produces native packages and repository snapshots;
- protected release automation signs a validated cohort, publishes its package
  objects to the active immutable backend, then publishes its repository
  metadata;
- APT, DNF, or pacman installs and updates Nucleus on Linux; and
- installing or removing an optional native package activates or deactivates
  its capability declaration as part of the package-manager transaction.

`collider-setup.sh` remains the one-time developer-tool bootstrap. Its Collider
launcher installation is not Nucleus product installation and is outside this
plan's package-manager boundary.

## Current State

Collider has no product installation surface. `collider run` publishes or
reuses the requested checkout-private development generation directly; its
active generation lives below `.nucleus/runtime/development-runtime`. The shell
recipe and runtime assembler describe runtime publication rather than
installation.

The Linux ABI contract provides the common relocatable runtime
payload, explicit host dependency contract, content-addressed generations, and
host-integration templates. The root `collider package linux-runtime` operation,
typed Debian, RPM, and Arch adapters, native archive assemblers, and
product-artifact envelopes are implemented and qualified for x86_64. The root SwiftPM closure resolves Swift System through one
pinned `nucleus-os` source identity. Every package and family cohort publishes
through the local product store, isolated APT/RPM/pacman roots exercise the full
install/upgrade/downgrade/remove lifecycle, and unchanged invocations reuse the
published cohorts. Package storage retains the active and one rollback cohort
and prunes product-store objects by exact retained-manifest
reachability. The Debian, RPM, and Arch qualifiers now consume
only exact stored artifact/provenance coordinates, validate the real archive
bytes, and execute synthetic lifecycle fixtures without source or producer
publication mounts. Local run `2026-09-11T16-12-48.453Z-40899` accepted this
boundary. Final version-bearing package lifecycle qualification and signed
repository snapshots remain pending.

Immutable releases are enabled for `nucleus-os/nucleus`. Existing runtime
publications fit below GitHub's per-asset limit. Final native package assembly
must enforce that limit for every package family rather than
relying on those preliminary measurements.

## Package Cohort

One release publishes a version-matched package cohort:

- `nucleus-runtime` contains the architecture-specific immutable runtime;
- `nucleus-session` contains systemd, PAM, Wayland-session, and host-integration
  policy;
- `nucleus-development-host` contains only the host capability dependencies
  needed to run user-owned development generations;
- `nucleus` is the complete-installation meta-package; and
- the family-specific Nucleus repository and keyring package enrolls the machine
  and carries signing-key transitions.

Packages whose runtime contracts cannot drift require the exact matching Nucleus
release. Architecture-neutral integration and enrollment packages are `all` or
`noarch`; runtime payloads are published for x86_64.

## Version Contract

Published nightly cohorts use one canonical version with the grammar
`YYYY.MM.DD.N`. The date is the UTC date on which the version is reserved. `N`
is a positive, unpadded decimal sequence that starts at `1` each UTC day and
increases for every reservation on that date. The complete cohort shares the
exact version. A second cohort reserved on 2026-08-27 is therefore
`2026.08.27.2`, regardless of when its qualification or publication finishes.

The protected nightly orchestration atomically reserves the next unused version
and binds it to one exact verified `main` revision and package-input cohort
before final version-bearing package assembly. It persists that immutable
binding before any final artifact is created. Retries reuse the reservation;
failed or abandoned reservations remain consumed, so gaps are valid and a
version is never reassigned. The allocator, not a runner clock, commit timestamp,
workflow attempt number, GitHub run number, or package backend, determines the
date and sequence.

Ordinary local and protected-main verification cohorts retain the
content-derived `0.0.0-dev.<digest>` version and cannot enter nightly signing or
publication. Nightly finalization wraps the exact already-qualified payload
trees in the reserved public version, then reruns package and repository
qualification over the final bytes. A source revision or digest does not appear
in the public version; the release index binds the version to the full revision,
input manifests, payload digests, package digests, and qualification records.

Package-family mappings preserve canonical ordering:

- Debian uses `YYYY.MM.DD.N` as the package version;
- RPM uses `YYYY.MM.DD.N` as `Version` and `1` as `Release`; and
- Arch uses `YYYY.MM.DD.N` as `pkgver` and `1` as `pkgrel`.

The release index, package metadata, immutable asset names, repository paths,
snapshot metadata, provenance, and GitHub release tag all carry the reserved
canonical version. Backend release counters remain `1`; a packaging correction
reserves a new canonical nightly version and produces a new immutable cohort.

## Repository Contract

The authoritative repository origin is `https://packages.nucleus-os.org`.
Nightly is the only repository channel. Its enrollment package configures one
machine for the nightly repository, and ordinary package-manager operations keep
that machine current. Nightly packages remain qualified, signed, immutable
cohorts; the channel name does not weaken any production artifact, security, or
rollback gate. Nightly is not a substitute for deploying an uncommitted
development generation. Beta and stable channels, enrollment packages, channel
objects, promotion operations, and support promises are deferred to the
[multi-channel release promotion plan](multi-channel-release-promotion-plan.md).

The origin is a narrowly scoped Cloudflare Worker with
[read-only R2 bindings](https://developers.cloudflare.com/r2/api/workers/workers-api-reference/)
to a repository-metadata R2 bucket and a future package-object R2 bucket. The Worker
serves immutable signed repository snapshots from the metadata bucket. It
routes immutable package-object paths by the release index: initially with an HTTPS
redirect to a versioned asset in an immutable GitHub Release, and after the
object-store cutover by streaming the content-addressed R2 object. It performs
no signing, publication, package selection, or mutation.

Nightly state is one small R2 object per package family. It
names an immutable repository snapshot by digest. Publication uploads and
verifies the complete snapshot before replacing that nightly object with one
atomic write. The Worker reads nightly state through its R2 binding
without edge caching. Immutable snapshot responses use cache keys containing
the snapshot digest and may be cached indefinitely. A client therefore observes
one complete old or new snapshot, never a partially uploaded directory or a
stale cached nightly mapping.

Package asset names include package family, version, and architecture and are
never reused. The GitHub release tag identifies the immutable Nucleus version
and build, never the mutable nightly pointer. A release is created as a draft,
receives the complete cohort, passes digest and size verification, and is
published only after every asset is present. Publication locks the assets and
associated tag.

Each natural native package is one release asset and must be smaller than 2
GiB. Assembly warns at 1.75 GiB and publication rejects an asset at or above 2
GiB before upload. Nucleus does not split one package into transport fragments
to evade the backend limit.

The first cohort containing a natural package at or above 2 GiB performs one
hard package-object cutover. That complete cohort and every subsequent cohort
stores all package objects in the dedicated R2 object bucket under
content-addressed, write-once keys. Earlier cohorts remain in their immutable
GitHub Releases. The origin paths, repository signatures, package signatures,
release-index digests, nightly-state model, and package-manager configuration do
not change. The R2 publisher refuses to overwrite an existing digest key; signature
and digest verification turn any storage substitution into a loud failure.

Repository paths are family-aware beneath the one nightly channel:

```text
packages.nucleus-os.org/apt/nightly/
packages.nucleus-os.org/rpm/nightly/
packages.nucleus-os.org/arch/nightly/x86_64/
```

## Publication Backend Matrix

| Payload | Backend | Mutation authority |
|---|---|---|
| Package and repository signatures | Protected signing environment | Release signer only |
| Repository HTTP origin | Cloudflare Worker at `packages.nucleus-os.org` | Infrastructure deployment only |
| Signed APT, RPM, and pacman snapshots and nightly state objects | Repository-metadata R2 bucket | Repository-metadata publisher only |
| Package objects before object-store cutover | Immutable GitHub Releases | GitHub release-object publisher only |
| Package objects from the cutover cohort onward | Package-object R2 bucket | R2 package-object publisher only |
| Build intermediates and compiler caches | Local Collider storage | Owning build identity only |

The release signer receives only the constrained signing subkey and has no
network publication credential. The release-object publisher receives GitHub
`contents:write` and no signing or R2 credential. The
repository-metadata publisher receives
[bucket-scoped R2 Object Read & Write access](https://developers.cloudflare.com/r2/api/tokens/)
to the metadata bucket and no signing or GitHub write permission. After
object-store cutover, the R2 package-object publisher receives Object Read &
Write access only to the object bucket and no signing credential. Build and
qualification runners receive none of these authorities. Worker deployment
uses a separate infrastructure identity and its runtime bucket bindings are
read-only.

APT receives deb822 source configuration, a repository-scoped `Signed-By`
keyring, and signed `InRelease` metadata. It never uses `apt-key` or a globally
trusted third-party key.

DNF receives a `nucleus-release` RPM that installs the repository configuration
and public key. Package signature checking and repository-metadata signature
checking are both mandatory. RPM-family dependency wrappers may differ between
Fedora, RHEL-compatible, and openSUSE environments while carrying the same
runtime payload.

Pacman receives a Nucleus keyring, mirror configuration, signed packages, and a
signed repository database generated by `repo-add`. Its repository requires
trusted package and database signatures.

The release root key remains offline. A constrained release-signing subkey signs
packages and metadata. A replacement key lands in the already trusted keyring
package before repository metadata begins using it. Compromise recovery revokes
the affected subkey through that same established trust path.

## Phase 1: Separate Development Staging from Installation

Status: complete.

Replace checkout-local product-installation terminology with a development
runtime publication boundary. Give the staged generation a checkout-private
path that does not imply a system prefix. Rename internal configuration and
actions where they describe staging, publication, or generation activation
rather than package installation.

Make `collider run` build or reuse this private generation directly. Preserve
content-addressed reuse, runtime validation, profiling, sanitizer selection, and
`--no-build` semantics without routing through a public install command.

Gate: every developer launch uses a validated private generation and no
developer workflow invokes `collider install session`.

## Phase 2: Emit Native Distribution Packages

Status: complete.

`collider package linux-runtime` emits real `.deb`, `.rpm`, and `.pkg.tar.zst`
cohorts for x86_64 from exact runtime publications. Each
package and family cohort is an immutable `ProductArtifactEnvelope` published
through `LocalProductArtifactStore`. Arch metadata, archive entry ownership and
mode, path containment, dependency closure, maintainer scripts, and clean
removal are validated from the package bytes.

The SwiftPM closure resolves the canonical Swift System identity through the
pinned `nucleus-os` mirror without a duplicate identity. RPM disables every
`__os_install_post` transformation, so the native package adapter never strips
or mutates an already-built payload. Package publication is
incremental. A final retention task runs on every package invocation after qualification,
keeps the active and one rollback generation, and prunes only known product and archive objects not referenced by
those retained cohort manifests; unknown store entries survive.

Gate evidence, recorded while arm64 was still a target: the corrected native
package, lifecycle, and retention graph succeeded in run `2026-08-16T17-27-41.466Z-39675` without an RPM
strip attempt; unchanged run `2026-08-16T17-45-01.664Z-43818` reused every
package cohort and qualification while still running reachability retention;
empty-cache dependency resolution selected the pinned forks without an identity
warning; and retention reduced package/product storage to two generations per
architecture with zero interrupted candidates.

## Phase 3: Finalize Versioned Cohorts and Assemble Signed Repository Snapshots

Status: deferred until Nucleus is distributed to Linux users. The native packages are built and pass their
lifecycle qualification on every protected-main sweep, so this phase resumes
from the state recorded here. Until then nobody installs Nucleus from a
repository, and signing, version authority, and repository assembly protect no
one.

Under the [hosted CI plan](hosted-ci-plan.md) no owned machine holds an
authority, so when this phase resumes the reservation ledger becomes a
dedicated reservation repository. A protected environment's GitHub App creates
a ref for the reserved `YYYY.MM.DD.N` version there, and GitHub's atomic ref
creation replaces the kernel lock and the local ledger file. The release signer
is a protected environment holding only the constrained signing subkey behind a
required reviewer. The increment recorded below keeps its contract tests; its
local ledger and lock are deleted when the repository ledger lands.

The first increment implements the offline reservation contract and authority
store in `NightlyReleaseContracts` and `NightlyReleaseReservations`, with the
standalone `nucleus-nightly-reservation` executable. The allocator binds a
request UUID to an exact source commit, verification run, immutable input
manifest digest, and UTC `YYYY.MM.DD.N` version. A kernel lock serializes
processes; a synchronized atomic ledger replacement commits the binding before
the command returns it. Same-request retries retain the binding across midnight
and re-establish durability after an uncertain commit. Abandoned reservations
remain allocated. Missing, malformed, or inconsistent state fails closed;
normal allocation cannot initialize an absent ledger or reset its sequence.

This executable is not exposed by Collider's build grammar or a remote workflow.
Its selection validates data shape, not GitHub authority. The next increment
authenticates the successful protected-main run and its immutable qualified
input manifest at the separate reservation identity, then passes the exported
reservation into version-bearing finalization. Authority provisioning and
state backup, final package lifecycle qualification, package-manager ordering
checks, deterministic repository assembly, and signing remain pending. The
reservation concurrency, retry, calendar, corruption, and process-boundary tests
passed [protected-main verification](https://github.com/nucleus-os/nucleus/actions/runs/33987869473)
at `3eea96c724ccfefa4009f7c68cb549984e300a17`. Build consumption identity was
named as the prerequisite to the next increment and is now complete, audited
against these contracts: a consumer is keyed by the content of what it
consumes, assessment is deferred until its producers complete, and packaging
inputs never become compiler inputs, so repackaging exactly the qualified
payload trees rests on enforced behavior rather than on convention. Placement-independent
execution now records two-checkout reuse and byte agreement plus deliberate reassembly of
the retained cohorts with matching archive digests. Reproduction
is no longer an unexecuted prerequisite to finalization. Require digest-bound
reproduction evidence at signing admission as part of this phase, and carry
that binding into Phase 6 publication. Requalify the final version-bearing
bytes and prove deterministic repository assembly with the explicit signing
inputs; development-cohort reproduction does not satisfy those final-byte gates.

Add protected nightly finalization after content-derived native package
production and qualification. Select one exact successfully verified `main`
revision, atomically reserve its `YYYY.MM.DD.N` version, and persist the binding
before producing version-bearing artifacts. Repackage only the exact qualified
payload trees and declared integration metadata; do not compile source or
substitute an input. Qualify the final versioned package bytes through every
package lifecycle gate before repository assembly.

Add deterministic repository assembly over that immutable versioned package
set. Produce:

- APT `Packages`, `Release`, and `InRelease` metadata;
- RPM `repodata` plus package and metadata signatures;
- pacman database, files database, package signatures, and database signature;
- enrollment packages, public key material, checksums, and provenance; and
- a machine-readable release index tying every file to the source, toolchain,
  architecture artifact, package cohort, and nightly publication state.

Repository assembly accepts the persisted version reservation, explicit signing
identities, and an immutable package set. It performs no upload and no source or
package download. The signing job can read the reservation and final package
artifacts but cannot allocate a version or publish externally. Unsigned local
test snapshots are a distinct test fixture and cannot satisfy a release gate.

Generate the family-specific repository enrollment and keyring packages here,
from the public half of the explicit signing identity. They carry repository
configuration, the active public key, and the key-transition contract and are
themselves members of the signed snapshot.

Before the first signed snapshot, every installed name -- executable and
library basenames, systemd units, `share/nucleus`, the reverse-DNS identifier,
and the environment-variable prefix -- comes from the single definition the
[runtime architecture](nucleus-runtime-architecture.md#product-identity)
requires; today each is spelled out in four to six Swift files.

Gate: concurrent reservations produce unique monotonically ordered versions;
same-reservation retries reproduce the same version and never consume a new
sequence; abandoned reservations are never reused; every package manager orders
same-day and next-day versions correctly; each package manager resolves and
verifies the complete signed cohort from a local copy of the generated snapshot;
independently repeated assembly over the same reservation, package set, and
signing inputs produces the same release index and repository contents; and
finalization performs no compilation, network access, or publication.

Reproduction at signing admission, carried from the retired
placement-independent build plan: qualification and delivery verify a cohort
by rebuilding it rather than by trusting the run that produced it. The package
entrypoint names the cohort and its publication as rebuild roots; a deliberate
rebuild reassembles at the existing artifact identity from qualified payload
inputs, at the declared output slots, without compiling source, and
product-store publication compares the complete manifest, archive digest, and
every file digest with the retained product. Deliberate reassembly already
reproduced the forty-eight retained cohorts with unchanged archive digests.
Signing admission requires reproduction evidence naming the exact admitted
cohort, and a cohort whose rebuild diverges or carries no evidence cannot
reach signing or publication.

## Phase 4: Remove Collider Product Installation

Status: complete. `collider install`, `collider install session`, the
component `install` entrypoint, the `install` graph operation, and their tests
are deleted. The shell exposes its checkout-private runtime through a
`development-runtime` entrypoint that only `collider run` requests. The
regenerated Collider skill names no installation command; `collider` passes 323
host tests and `collider/engine` 284. The Linux-only operations module is
compiled by no lane today, so its share of the change was reviewed rather than
compiled; it removes the install leaf and renames one entrypoint reference.

Move every remaining caller to development staging, native packaging, or the
installed native-package boundary. Then delete, in one cutover:

- `collider install session`;
- the root `collider install` command group;
- component install entrypoints and checkout installation-prefix policy; and
- obsolete parser, capability, action, and installation tests.

Regenerate the repository-scoped Collider skill from the reduced grammar.
Collider help and documentation describe only build, test, development run,
package, and inspection responsibilities.

Gate: no public Collider grammar, component entrypoint, workspace path, or test
models product installation, and the macOS and Linux Collider command trees
share that invariant.

## Phase 5: Qualify One Artifact Across Distributions

Status: deferred until Nucleus is distributed to Linux users, after Phase 3.

Exercise one exact staged artifact digest, built once, from the signed
snapshots Phase 3 produces, in a sequential matrix of workflow `container:`
jobs on hosted `ubuntu-26.04` runners, each image pinned by digest:

1. Ubuntu 26.04 LTS, the minimum supported glibc ABI;
2. the current Fedora release; and
3. Arch Linux, the rolling distribution.

Each environment validates ELF loading and relocation; Swift and C++ runtime
availability from the staged artifact; systemd user-unit validity; private
D-Bus session construction; PAM service discovery without interactive
authentication; Wayland and Xwayland process discovery; libseat backend
discovery; Vulkan loader and ICD discovery on lavapipe; and compositor, shell,
and supervisor startup through noninteractive lifecycle tests. The matrix
consumes the published output by digest and never invokes SwiftPM, a native
build action, or an external network. It does not rebuild Nucleus or keep
distribution-specific expected binaries: a failure is a violated platform
contract or an incorrect packaging adapter. Package installation, upgrade,
rollback, and removal qualification remain Phase 7.

Gate: the same artifact digest passes the complete matrix.

## Phase 6: Publish Qualified Repository Cohorts

Status: deferred until Nucleus is distributed to Linux users, after Phase 5.

Protected publication consumes only trusted-`main` package bundles and
digest-bound qualification records accepted by the hosted CI contract. It
rejects PR-owned, missing, stale, translated, wrong-platform, or
wrong-capability evidence and performs no compilation, package assembly, or
artifact substitution. It accepts only a finalized cohort whose immutable
version reservation names the same revision and inputs. Publication cannot
allocate, renumber, or replace that version.

Before the hard object-store cutover, release automation creates one draft
GitHub Release for the versioned cohort, uploads every package object, verifies
the remote asset sizes and digests against the release index, and publishes the
immutable release. After the cutover, the corresponding publisher instead
writes and verifies the complete cohort under absent content-addressed keys in
the package-object R2 bucket.

The repository-metadata publisher uploads the complete signed snapshot beneath
its digest in the metadata R2 bucket, reads it back for verification, and writes
the family nightly object last. That final atomic object write is
the visibility point. The publisher has no package-object or Worker deployment
credential. A published package version is never replaced.

Retain prior cohorts needed for supported rollback. Prune nightly snapshots and
package objects only after they leave the bounded rollback retention set and no
retained nightly snapshot references them. Before object-store cutover, pruning
deletes the whole eligible nightly GitHub Release; it never edits an immutable
release or removes an individual asset. After cutover, a separate retention
identity removes unreferenced immutable snapshot prefixes and content-addressed
R2 objects. Retained rollback cohorts are not prunable.

Gate: an interruption before package-object publication exposes no cohort; an
interruption before the final nightly-object write leaves the previous snapshot
active; a completed nightly write cannot reference a missing or unverified
package object; and the Worker origin serves the exact qualified cohort named by
the trusted release index.

## Phase 7: Publish and Qualify the Nightly Update Lifecycle

Status: deferred until Nucleus is distributed to Linux users, after Phase 6.

Publish only nightly repository snapshots. Enroll clean Ubuntu, Fedora, and
Arch systems through the nightly repository package or documented trust
bootstrap. Qualify on x86_64:

1. clean repository enrollment and installation;
2. ordinary package-manager upgrade between two same-day cohorts and from the
   final retained cohort of one UTC day to the first cohort of the next;
3. interrupted download and interrupted transaction recovery;
4. explicit downgrade to a retained prior cohort;
5. signing-key transition through an earlier keyring update;
6. removal without deleting user-authored or persistent product state; and
7. reinstallation after removal.

Qualification also proves that retries preserve the reserved version, gaps from
abandoned reservations do not break package-manager ordering, the release index
resolves every public version to one exact revision and digest set, and neither
the nightly publisher nor a runner clock can choose or mutate version identity.

No active workflow creates beta or stable metadata, enrollment, credentials, or
publication state. Nucleus OS images carry the nightly repository configuration
and keyring at image creation, so their first update uses the ordinary package
manager without a bootstrap step.

Gate: a nightly-enrolled system remains current through ordinary `apt upgrade`,
`dnf upgrade`, or `pacman -Syu`; no Nucleus updater or Collider command
participates, and the publication surface contains no beta or stable channel.

## Phase 8: Qualify the Artifact on Physical Hardware

Status: deferred until Nucleus is distributed to Linux users, after Phase 7.

Run the already-qualified artifact, installed from its signed cohort, on the
developer's Linux machine. The hand-run session checks, on the RTX 4070 Ti that
drives the desktop and never the RTX 4090, are those of Phase 3 of the
[Wayland compositor residual qualification plan](wayland-compositor-residual-qualification-plan.md),
which owns physical DRM and session qualification; this phase binds that
record to the exact package cohort. The record names the graphics driver,
kernel, seat provider, and distribution, none of which becomes an artifact
selector: a driver-specific failure is fixed at the Vulkan or kernel boundary
and requalified under the same runtime contract.

Gate: the installed artifact passes physical session qualification without
distribution-specific Nucleus code or build outputs.

## Phase 9: Run Development Generations Beside the Installed Session

Status: deferred until Phase 2 of the [hosted CI plan](hosted-ci-plan.md)
builds the Linux graph on the Linux role.

`collider run` on the developer's Linux machine builds or reuses a development
generation from the developer's checkout, in the developer's own store, after
the production artifact, qualification, package, and update contracts are
complete. It selects one
runtime build selection, including debug, release, Tracy, or a sanitizer. The
generation identity includes the complete Git working-copy identity, toolchain
and native dependency identities, optimization, and instrumentation selection,
so uncommitted work cannot be mistaken for a qualified product artifact or
repository release.

Development generation assembly belongs to the platform-neutral Linux artifact
graph, not `ColliderLinuxOperations`. It reuses the portable product-artifact
identity, file-tree digest, executable metadata, and local validation primitives
of the product artifacts the [hosted CI plan](hosted-ci-plan.md) publishes,
while remaining a distinct unsigned artifact type
with no qualification or publication authority. The task graph rebuilds only
invalidated inputs: a compositor edit does not rebuild an unchanged native
dependency. This path invokes no CI job, release signer,
native package assembly, repository publication, or package-manager refresh.

Publish the generation from the developer's Collider store into a temporary
directory below the developer's development store:

```text
${XDG_STATE_HOME:-$HOME/.local/state}/nucleus/development/
  <workspace-identity>/generations/<digest>/
```

Files unchanged from the preceding generation become hard links to it. Validate
the published manifest and file digests before atomically renaming the
temporary directory and replacing the workspace's `current` symlink. A failed
or interrupted publication leaves both the previous current generation and the
package-managed Nucleus installation untouched.

The development store is mode `0700`, publication refuses symlinks that escape
it, and the generation is not signed as a release. Its integrity comes from the
validated generation manifest. It is never admitted into a
package repository or a system-owned installation prefix.

The generation carries a self-contained
`nucleus-development-session` launcher. A stable user-level symlink points to
the workspace's current launcher; no package-managed executable interprets a
private development manifest or private same-build protocol. The launcher sets
workspace-specific configuration, data, state, cache, runtime, socket, and log
roots so the development session cannot read or mutate the installed nightly
session's operational state by accident.

`collider run` never launches the compositor. The developer switches to a
free local virtual terminal, logs in normally, and invokes the development
launcher there. Logind or the selected seat provider transfers DRM and input
ownership as the active VT changes; the package-managed session and development
session do not attempt simultaneous KMS ownership. Switching back resumes the
package-managed session through its ordinary seat pause/resume lifecycle.

The target satisfies host dependencies through its enrolled package repository.
The `nucleus-development-host` package provides the runtime-only host capability
dependencies for a target that does not otherwise have Nucleus installed. It
does not contain a Nucleus runtime or grant a development generation additional
privilege.

Retain the current generation, a bounded number of prior generations, and every
generation held by a live session lease. Pruning takes the generation's lease
lock non-blockingly and cannot remove files from a running session.

Gate, checked by hand on the developer's Linux machine: it can run signed nightly packages on its primary VT,
build a dirty debug or release generation from its checkout, run that
generation on another VT, switch between them through normal seat handling, and
remove every development generation without changing package-manager state or
installed Nucleus state.
