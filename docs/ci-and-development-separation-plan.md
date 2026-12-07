# CI and Development Separation Plan

Status: superseded by the [hosted CI plan](hosted-ci-plan.md). With no CI
tenant on any owned machine, every account's own store and the deletion of the
launcher, the machine-wide lease, and the builder account land in its Phase 5,
and product fetch by task identity lands in its Phase 3.

## Invariant

Every developer, the maintainer included, develops Nucleus the same way: an
ordinary clone anywhere on a supported host, `./collider-setup.sh`, and
`collider` running in the invoking account against that account's own Collider
store. Owning a CI host changes nothing about how its owner develops on it.

Protected-main CI is a separate tenant of each host it runs on. Its
`nucleus-builder` account owns its checkout, store, container service, and
runner. It runs the same setup and the same `collider` a contributor runs, and
`collider verify all` is the only command it runs. Development and CI share no
store, execution lease, container service, checkout, or read access, and
neither account can read the other's files. What crosses between them is what
crosses for every contributor: the published SDK, protected-main's verified
products, and the workflow's diagnostic artifacts.

A store belongs to one account and serves every clone that account owns. Its
execution lease admits one task graph at a time, so the
[placement-independent](placement-independent-build-plan.md) binding of a
checkout to `/nucleus/workspace` holds per store, and two clones of one account
reuse each other's work. On macOS each account's store lives on the host's
case-sensitive `/Library/Nucleus` volume, which holds stores and nothing else.
On Linux it lives in the account's XDG base directories, on the host's
case-sensitive file system.

The CI tenant admits work against a declared share of the machine, so a sweep
never starves the developer and the developer never blocks a sweep.

## Why

The shared machine store was built to hand warm state between CI and
development. So were the root launcher that re-runs development builds as the
builder and the machine-wide lease that serializes them. That was worth it when
a cold build meant AOSP, Chromium, and a self-built Swift toolchain. Those
builds are gone: CEF comes from its official distributions, core Skia is
upstream, and Linux builds on the stock Swift toolchain. What remains costly
from cold is Skia, Hermes and the React Native native SDK, the Linux sysroot,
and the builder images, which Phase 4 fetches from protected main.

The shared model costs something on every build. A development build waits
behind a sweep for the sweep's whole duration. The maintainer's workflow
differs from the one a contributor gets: an identity-crossing sudo launcher, a
canonical checkout path, a read-only view and traverse gates over the checkout,
and a read group for run records. The single-account path a contributor gets
is the one nobody exercises. On Linux, rootless Podman keeps its storage per
user, so a store shared across accounts works against the backend the
[Linux x86_64 build host](linux-x86-64-build-host-plan.md) adopts.

## Decisions and Their Costs

- Development builds run as the developer. The builder account contained the
  native build code that a dirty local tree executes; that containment ends,
  and the developer's account runs build code as every contributor's already
  does. Linux and Android compilation stays in offline containers. The builder
  account still contains unattended protected-main execution and holds the
  runner registration.
- Each store warms itself. The developer no longer starts from CI's warm state,
  so the cold build Phase 2 measures sizes the product fetch of Phase 4.
- A CI host holds two stores. Each store's retention and capacity declarations
  apply to that store alone.
- CI's share of the machine is admitted capacity, not a scheduling class. The
  background QoS class confines a process to the efficiency cores on Apple
  silicon: one test bundle took 534.9 seconds under a background runner and
  127.8 seconds at the standard class, as recorded in Phase 5 of the
  [GitHub Actions self-hosted CI plan](github-actions-self-hosted-runner-plan.md).

## Current State

On the M2 Ultra, `/Library/Nucleus/Collider` is one machine store owned by
`nucleus-builder` and readable by the `nucleus-build-state` group. A command
that executes a task graph from the interactive account re-runs itself as the
builder through `/usr/local/bin/nucleus-builder-run` and its sudoers entry. The
launcher admits only the canonical development checkout at
`/Library/Nucleus/checkout`, which the builder reads through a read-only view,
traverse gates, and an inheritable deny entry. One root-owned lease file
serializes every task graph on the machine. `MacOSMachineStorageLayout`
resolves the machine store; the per-user layout under `~/Library` serves only a
host with no provisioned store. Setup refuses Linux. As written, Phase 4 of the
Linux x86_64 build host plan reproduced the M2's model on the Linux host.

## Phase 1: Qualify Two Tenants on One Mac

Run two Apple-container services at once, one per account, each in its own
user launchd domain with its own application root on a case-sensitive APFS
volume, and execute the Android native lanes in both concurrently. The Linux
equivalent, two rootless Podman users under systemd user slices, is qualified
as part of Phase 4 of the Linux x86_64 build host plan.

Gate: both services complete the Android native builds concurrently. Neither
account can list, attach, or remove the other's images, volumes, or containers,
or reach the other's XPC endpoint. Stopping one service leaves the other's
running containers untouched.

## Phase 2: Give Every Account Its Own Store

`/Library/Nucleus` becomes a case-sensitive APFS volume, recorded in
`/etc/fstab` by volume UUID. Each account's store is
`/Library/Nucleus/<account>/`, with the `configuration`, `state`, `cache`, and
`logs` roots, owned by that account at mode 0700. Its development signing
material, Apple-container application root, and execution lease live inside it.
This phase absorbs the case-sensitive store volume that the case-sensitive
build inputs plan, since deleted, required.

A one-time host operation, in the manner of
`relocate-authoritative-checkout.sh`, performs the move. It refuses to run while
a Collider run or an Actions job is active, and stops the runner, its watchdog,
the boot coordinator, and the builder's container service. It moves the
development checkout to `~/Developer/nucleus` in the developer's home, renames
the existing tree aside, and creates the volume. It copies the builder's store
onto the volume as `/Library/Nucleus/nucleus-builder/`, preserving ownership,
and renames the builder's volumes to their new owner. The developer's store
starts empty. The operation then restarts the builder's services and verifies
the host contract. The renamed tree is deleted only after a protected-main
sweep passes on the new volume.

Collider resolves its store from the invoking account alone. The lease file
lives in the store's `state` root. Collider never crosses identities. Delete:

- the re-run-as-builder path and its announcement;
- `nucleus-builder-run`, its command grammar, and its sudoers entry;
- the root-owned machine-wide lease and its installation;
- the `nucleus-build-state` group;
- the builder's read access to the development checkout, with its traverse
  gates and deny entry;
- the launcher's canonical-checkout admission, so any clone runs;
- the machine-store branch of `MacOSMachineStorageLayout`.

`collider adopt` stays the only path by which generated output enters a
checkout, because no build writes the checkout it reads.

Each store declares the cores and memory its scheduler admits against. The
developer's store admits against the whole machine. The builder's store
declares a share that leaves the developer interactive headroom, and its runner
and container service keep the standard QoS class.

This phase lands with revisions of the
[Collider architecture](collider-architecture.md) (hosts, accounts, and
execution admission), the
[build storage architecture](collider-build-storage-architecture.md) (the
macOS host layout), the invariant, threat model, and Phases 4 and 5 of the
GitHub Actions self-hosted CI plan, `collider doctor ci-macos-builder`, and the
Collider skill.

Gate:

- `collider` run from the developer's account builds and tests in-process,
  with no identity crossing or password prompt, and writes only the developer's
  store.
- A protected-main sweep and a developer `collider test core` run concurrently
  to success.
- The builder cannot read the development checkout or the developer's store,
  and the developer cannot read the builder's.
- A second clone in the developer's account reuses every task of the first.
- A dirty-tree build in the developer's store observes every declared
  working-copy change, a source mutation during execution supersedes the run,
  and committing the identical tree compiles nothing again.
- The developer's first build of each lane is cold, and its wall time is
  recorded here.
- The developer's incremental `collider test core` latency during a running
  sweep, and that sweep's wall time under its share, are recorded here against
  the last sweep before the split.
- No launcher, sudoers entry, machine-wide lease, or build-state group remains
  on the host.

## Phase 3: Make CI Commissioning a Contributor Setup

Setup is the whole of what a development host needs. On a fresh Mac,
`./collider-setup.sh` validates Xcode, creates the `/Library/Nucleus` volume
when it is absent (setup's one administrator step), creates the invoking
account's store, builds Collider, and installs the shim. A container service
starts the first time a task needs one, so a contributor who builds only macOS
lanes runs none.

Commissioning a CI host creates the `nucleus-builder` account, runs that same
setup as the builder, and installs only what CI adds: the runner, the boot
coordinator, the watchdog, and the quarantine command. The provisioning scripts
carry no store layout, store ownership, or container-root configuration of
their own.

Gate: a fresh macOS account on the M2 completes setup and `collider test core`
with nothing installed beyond setup. The commissioning scripts create no
Collider storage. `collider doctor ci-macos-builder` verifies the builder's
store through the same checks `collider doctor` applies to any account.

## Phase 4: Fetch Protected-Main Products

Placement independence gives a product the same task identity on every host
with the same toolchain. Each protected-main revision that passes verification
publishes the products of tasks declared fetchable: the builder images, the
Linux sysroot, the Skia bundles, Hermes, and the React Native native SDK. They
go to GHCR as OCI artifacts. Each carries a GitHub artifact attestation that
binds its digest to the repository, the protected-main workflow, and the
revision. Publication runs in the job that publishes the SDK, never in a
verification job.

Before it executes a fetchable task, Collider's host acquisition looks up the
task's identity, verifies the attestation, and imports the product into the
store; a hit runs no build, and a miss builds locally. CI tenants never fetch,
because they produce what others fetch. The maintainer's development accounts
fetch exactly as a contributor's do.

This is the build-input acquisition boundary the build storage architecture
names for contributor OCI inputs. It moves finished products, never build
state, so it keeps the Linux x86_64 build host plan's rule against a cross-host
action cache. It lands after Phase 6 of that plan, which puts the x86_64
products in the M2's product store.

Gate:

- A fresh account on each host, with the toolchain protected main used,
  fetches every fetchable product of the current main revision and builds the
  rest. Its cold build time is recorded beside Phase 2's.
- A tampered product fails import, as does an attestation that names another
  repository, another workflow, or a revision outside protected main.
- An account on a different toolchain misses, and builds locally.

## Explicit Non-Goals

- Do not share a store, lease, container service, or read access between
  accounts, or seed one store from another.
- Do not run development builds through the builder account, or reintroduce an
  identity-crossing launcher.
- Do not move CI's runner or container service to the background QoS class.
- Do not fetch first-party Swift build state, add an action cache, or add
  remote execution. Only declared products cross.
- Do not verify contributor pull requests here. The
  [contributor CI plan](contributor-ci-plan.md) owns that, on GitHub-hosted
  runners alone.
