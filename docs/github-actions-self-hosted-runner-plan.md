# GitHub Actions Main-Only Self-Hosted CI/CD Plan

Status: active

## Invariant

Nucleus CI/CD executes only for an exact revision on protected `main`. A push to
`main` and an owner-authorized manual rerun of a `main` revision invoke the same
complete Collider build, test, artifact, and qualification graph. A protected
delivery operation consumes the resulting qualified artifacts without rebuilding
them.

Remote branch pushes, pull requests, forks, and pull-request-associated
dispatches are unsupported. They do not schedule Nucleus compute. Any remote
event or revision that reaches a shared entrypoint outside the declared `main`
contract fails before checkout, Collider setup, or repository-controlled
execution. Expanding automated CI to untrusted revisions requires a separate
future threat model and plan.

The personal M2 Ultra is the only macOS builder. Automated `main` runs and
locally initiated builds execute through one dedicated non-admin macOS
account, `nucleus-builder`. They therefore use the same per-user Collider host
storage, Apple-container service, OCI images, persistent workspaces, compiler
caches, downloaded inputs, staged SDKs, and incremental build state. A pipeline
does not start from a clean build unless declared cache invalidation or incident
recovery requires it.

The Actions listener and Apple-container service inhabit the same
`user/nucleus-builder` launchd domain. Matching Unix UIDs are insufficient:
Apple Container publishes its XPC API as a per-user Mach service, which a
system-domain LaunchDaemon cannot resolve even when launchd assigns that daemon
the builder UID. Both services are persistent LaunchAgents, while the runner
installation and its registration credentials remain root-owned and immutable
to jobs. The runner descriptor lives in the root-owned host-contract directory,
not a global LaunchAgents directory that macOS independently loads into login
and background sessions. Finalization drains the system, GUI, and user-domain
legacy instances, then bootstraps exactly one agent from the builder identity
into `user/502`; selecting that namespace alone does not drop a root caller's
Unix credentials. A healthy builder-domain agent is preserved across repeated
finalization so its live GitHub broker session is not discarded. Finalization
refuses migration while an exact runner worker is active. Verification resolves
the live PID from launchd, requires UID 502 and exactly one installed
`runsvc.sh`, and rejects remaining system, root, developer, or GUI jobs.

Finalization also reconciles the complete bounded Actions work root left by a
retired service: checkouts, action caches, tool state, and bookkeeping are all
builder-owned. The traversal does not follow job-created symbolic links. Git
therefore validates CI-owned source by ordinary ownership rather than a broad
safe-directory exception. The workflow asserts both the executing user and
checkout owner immediately after checkout, before any repository-controlled
executable runs.

The interactive `maddy` account owns the authoritative development checkout,
personal credentials, and remote-development sessions but runs no GitHub
Actions service. CI uses a separate clean checkout owned by `nucleus-builder`.
A locally initiated build may instead give `nucleus-builder` read-only access to
the authoritative checkout so committed, modified, deleted, untracked, and
dirty-submodule source can build before it reaches `main`. The accounts share
host execution admission and that narrow read-only source view, not home
directories, credentials, checkout write access, or general writable files.

GitHub Actions remains orchestration around Collider, not a second build
system. Workflow YAML selects an immutable `main` revision, runner capability,
and existing Collider commands. Collider owns dependency planning, offline
Apple-container execution, persistent workspaces, artifacts, logs,
cancellation, cache validity, and host-wide execution admission.

Remote development is defined by the
[macOS Remote Development Plan](macos-remote-development-plan.md). Automated CI
never uses the authoritative development checkout. Local execution reads it in
place without uploading or copying it into a second source authority and does
not introduce a Collider worker daemon, source-snapshot service, or
remote-execution protocol.

## Current State

The checked-in workflow admits only pushes to `refs/heads/main` and manual
requests naming an exact commit already reachable from protected `main`. A
GitHub-hosted preflight validates the repository, event, workflow ref, full
revision, and main reachability before checkout. The admitted revision alone
may address the fixed `nucleus` runner group and `nucleus-m2-ultra` label, where
Collider independently validates the protected-main provenance contract. The
runner group, builder account, and registered runner are provisioned, and
protected-main verification runs green on the M2 Ultra for both a `main` push
and an exact-revision manual dispatch.

Protected-main verification now plans the complete build and test closure once
through `collider verify all`. Prepared planning state is shared by assessment
and execution, the scheduler starts runnable work on the critical path while
preserving exclusive claims, and each Swift test product emits per-test xUnit
timings. Revision `e4a3962a39893be41715ca5f7a38fd01aa8fe8ed` passed the complete
55-task selection; a subsequent authoritative-checkout plan of that exact
revision found all 41 cacheable tasks valid and selected only the fourteen
declared always-run or SwiftPM-incremental test tasks. That establishes
automated-to-local warm-state reuse without repeating the verification sweep.

The builder account now owns the materialized dependency graph in the machine
store. The bounded `collider build all` lane has run from the clean Actions
checkout and completed all 43 catalog tasks for both Linux architectures. Its
first successful run found 4 tasks current and executed 39, including the newly
pinned SwiftPM overlay and its regression test. That run proves the Actions
checkout can execute the complete bounded build through the shared
Apple-container service and persistent store. A documentation-only follow-up
exposed product-source provenance in every ordinary recipe identity and was
cancelled after planning. After product provenance moved exclusively to Linux
package and source-snapshot construction, one transition run established the
corrected identities. The next documentation-only Actions run then planned 31
of 34 lowered tasks current, executed only the three declared always-run source
discovery tasks, invoked SwiftPM zero times, and completed its Collider graph in
24.3 seconds. This proves clean-checkout CI-to-CI reuse.

The first source-equivalent local follow-up exposed the remaining ordering
defect before it could become accepted evidence: the privileged local launcher
sets `NUCLEUS_REVALIDATE_SOURCE=1` to require a fresh source-boundary check, while
the Actions runner does not. Collider was projecting that invocation coordinate
into every recipe environment, so the local plan found only 6 tasks current and
37 dirty. The run was interrupted during its first expensive image producer.
Task environments now exclude source revalidation, workspace selection, and run
log coordinates alongside product provenance. Those values control how one
invocation enters and records Collider; they do not describe what a task builds.
A regression test proves that changing every invocation coordinate leaves the
complete task environment equal. The transition run completed all 54 selected
execution tasks under the narrowed identities. The first reverse-order
measurement then exposed one placement value still encoded opaquely:
`CCACHE_BASEDIR` carried the physical checkout root through task and container
environments. Environment values and host SwiftPM arguments now resolve through
the same placement map as files and compiler arguments. The subsequent
two-ordering gate is accepted in the
[placement-independent build plan](placement-independent-build-plan.md): both
orderings reuse 130 of 160 tasks without repeating compilation, and shared
product manifests establish byte agreement across checkout authorities.

The installed workspace launcher fingerprints Collider's actual compilation
closure rather than the repository commit or Git representation. Tracked and
untracked inputs contribute their effective paths, Git modes, and content
digests; deleted inputs contribute their absence. A commit that changes no
Collider compiler input, including committing an already-built dirty Collider
tree unchanged, therefore does not rebuild the host CLI before the task graph
can measure reuse.

Collider already represents runner, execution, and artifact platforms
independently. It owns typed Apple-container lifecycle, offline OCI execution,
durable runs, content-derived task identity, persistent build workspaces,
cancellation, logs, and cleanup. Its execution lease serializes task-graph
execution across every account on this host, through one root-installed inode no
account can replace, while retaining internal task and architecture concurrency.

Collider now also owns the portable product-artifact contract, a tested local
content-addressed product-store primitive, distinct provenance identities, and
digest-bound qualification records. Effective Git-owned source and task
identities are independent of checkout placement and of whether identical
contents have been committed. Native package producers publish through that store, and protected-main
verification includes both architecture cohorts and package lifecycle checks.
Both architecture package qualifiers now pass from a source-free, cache-free
store view. Phase 6 still owes native/hardware qualification and delivery
admission against the resulting digest-bound evidence.

Collider also owns the patched Linux SwiftPM/SwiftBuild host-tool closure. The
root pins the Nucleus forks as submodules; host resolution materializes their
exact dependency closure, an offline arm64 container compiles the unified
`swift-package-manager` executable in a persistent workspace, and Collider
assembles and validates the
bounded overlay as a host artifact mounted read-only by production SwiftPM
actions. The single stable builder image does not contain or depend on that
artifact, so overlay revisions reuse it and avoid repeated OCI unpacking.
Production actions invoke only the mounted executable; the official adjacent
SwiftPM remains available solely for bootstrap work. This work is part of the same cacheable graph used locally and
later by self-hosted `main`. There is no GitHub-hosted overlay workflow or
separately published overlay release.

The same graph no longer creates entrypoint-only variants of the native image
for AOSP, gfxstream, Chromium, or Swift target-runtime work. Those actions mount
their hashed operational entrypoint read-only and reuse the dependency image.
Entrypoint changes therefore preserve the shared image layers and avoid repeated
Apple Container import and unpack costs. Collider also verifies that every
recorded clean image producer still has its exact local runtime digest before a
job may reuse it.

The builder identity owns the persistent machine store, Apple-container state,
compiler caches, and workspaces shared by local and automated invocations.
Workspace identity is independent of checkout placement. The installed root
launcher admits local execution through the same builder identity without
sharing personal credentials or granting checkout write access. Allocation
reporting and workspace reclamation are implemented. The remaining acceptance
work is the controlled restart, network-denial, quarantine/recovery, and final
release-pipeline exercises described below.

## Threat Model and Host Roles

Only protected `main` is authorized for remote execution and delivery. The sole
developer may explicitly initiate local execution of the authoritative
checkout before commit. In both cases build code is native code. A compromised
dependency, toolchain, checkout, local modification, or main revision can read
and modify every byte visible to `nucleus-builder`, including its persistent
caches. The builder account is therefore a containment boundary around
reconstructible project state, not proof that executed code is harmless.

The M2 Ultra roles are:

- `maddy` owns personal data, credentials, the authoritative checkout, and
  interactive development, and can authorize builds and delivery operations
  through one sudoers entry admitting only the root build launcher, which grants
  no shell and no other privileged path;
- `nucleus-builder` owns the clean `main` checkout, GitHub Actions runner,
  Apple-container service, and every write to the machine-owned build store
  holding the shared cache, persistent workspaces, staged build artifacts, and
  run records, and receives read-only access to the Nucleus development checkout
  for an explicitly initiated local build;
- native Linux and physical GPU/DRM qualifiers receive only immutable artifact
  bundles and emit digest-bound qualification records; and
- signing, GitHub Release publication, R2 publication, contributor-input
  publication, and Worker deployment remain separate protected identities that
  the builder and qualifiers cannot assume.

The account boundary protects ordinary personal files and credentials from
ordinary builder processes. It does not isolate the personal account from a
macOS kernel, firmware, hypervisor, privileged host-service, or hardware escape
on the same physical machine. That residual risk is accepted by the one-M2-Ultra
requirement and is recorded explicitly rather than hidden behind a second user
account or an Apple container.

Persistent cache reuse is intentional persistence inside the trusted builder
domain. A suspected compromise quarantines the builder account and all of its
cache and workspace state. Normal pipeline completion never performs that
recovery operation.

## CI Event and Trust Contract

The repository has four supported remote event classes:

1. A push to `refs/heads/main` verifies that exact commit and produces qualified
   but unpublished artifacts.
2. An owner-authorized manual invocation reruns an exact commit already present
   on protected `main`, using the same workflow, builder identity, commands, and
   cache.
3. An owner-authorized nightly-finalization operation selects an exact
   successfully verified protected-`main` revision, consumes its immutable
   `YYYY.MM.DD.N` reservation, produces and qualifies the final version-bearing
   package cohort, and signs its repository snapshot without compiling source
   or publishing externally.
4. An explicitly authorized delivery operation consumes the successful final
   artifacts and qualification records for that reservation and publishes them
   without compiling source, assembling packages, signing, or changing the
   version.

Every other event class is unsupported. The repository subscribes to no branch
push or pull-request event. A reusable or manually dispatched entrypoint
validates the repository, event, full revision, and `refs/heads/main` membership
before it requests a source checkout or invokes a repository-controlled file.

A local invocation is not a CI event. It originates from the authenticated
interactive M2 Ultra session, names the authoritative checkout and a typed
Collider operation, and may build its current committed or dirty source. It
uses the shared builder account and cache but records local-dirty provenance,
cannot request a native release qualification, and cannot satisfy a signing or
publication gate.

Build and qualification jobs have read-only repository permissions, disable
persisted checkout credentials, and receive no repository, organization,
environment, signing, package-publication, or personal secret. The job-scoped
GitHub token is the only workflow credential visible to a build, and its
authority is limited to reading the exact repository revision and reporting the
current run.

Nightly version reservation, signing, and publication use mutually exclusive
protected identities. The reservation authority can atomically allocate and
persist a version-to-revision binding but cannot build, sign, or publish. The
release signer receives only the constrained signing subkey, finalized inputs,
and immutable reservation and has no version-allocation or network publication
credential. The GitHub release-object publisher receives `contents:write`; the
repository-metadata publisher receives Object Read & Write access only to the
metadata R2 bucket; the contributor-input publisher receives `packages:write`;
and the post-cutover package-object publisher receives Object Read & Write
access only to the package-object R2 bucket. Worker deployment uses a separate
infrastructure identity. No build, qualification, signing, publication, or
deployment job receives more than one of these authorities.

## Phase 1: Define Portable Product Artifacts and Qualification Evidence

Status: complete

Collider defines one content-addressed product-artifact envelope before a CI
workflow, package publisher, or development transport consumes it. Every
transferable product bundle carries a manifest containing:

- source and submodule closure identities;
- producing task identity;
- runner, executor, and artifact platforms;
- toolchain, Swift SDK, native SDK, and builder-image identities;
- build configuration and semantic build arguments;
- archive, file-tree, and individual file digests;
- executable metadata and dynamic-library closure;
- producer trust domain; and
- required qualification roles.

Placement-only checkout, cache, home, workspace, and output roots are
canonicalized before encoding identity. Semantic relative paths and file
contents remain intact. Artifact construction rejects an identity containing an
unrecognized absolute host path
instead of producing a bundle that another runner or qualifier cannot validate.

Task source identity comes from the effective Git-owned file tree: tracked
contents after applying modifications and deletions, non-ignored untracked
files, executable bits, symlink targets, and nested-checkout trees. The same
effective tree has the same cache identity before and after commit and from the
builder CI checkout or authoritative development checkout. Base commit, branch,
dirty paths, and protected-`main` authority are recorded separately as
provenance; those facts decide releasability but do not force identical source
bytes to compile twice. Any task whose result genuinely consumes Git metadata
declares that metadata as a semantic input.

The same canonical identity and digest primitives serve domain-specific
contracts without making those contracts interchangeable. A CI product bundle,
digest-bound qualification record, package release index, allowlisted GHCR
contributor input, and unsigned dirty development generation remain distinct
types with distinct authorities and storage boundaries. There is no generic
remote artifact cache, generic publication operation, or implicit conversion
between those domains.

Qualification consumes only an immutable product bundle and its manifest. A
native Linux or physical GPU/DRM qualifier emits a separate record bound to the
artifact and provenance digests, evidence, trust domain, and declared
capability. Cross-build inspection and
Apple-translated execution cannot satisfy native kernel, performance, GPU, DRM,
or release gates.

Collider defines and behaviorally validates a local filesystem artifact store.
Production package publication adopts it in Phase 3 of the package plan, and
the complete verification graph adopts it for product and qualification
exchange in Phase 6 below. Reconstructible Chromium, AOSP, Swift, native-SDK,
compiler-cache, incremental-workspace, and pre-package artifact state do not
enter GitHub Actions caches or release assets. The package plan alone defines
the final release index and immutable package-object publication boundary.

Gate evidence: Collider tests prove identical product identity across relocated
checkout, cache, home, workspace, and output roots; identical source and task
identity immediately before and after commit; distinct local and protected-main
provenance; invalidation by source, toolchain, configuration, target, and
semantic argument; rejection of undeclared absolute host paths; source-free and
cache-free validation in a clean artifact store; archive substitution and
payload corruption failure; multiple provenance authorities for one bundle;
and rejection of cross, translated, and nonphysical qualification capabilities.

## Phase 2: Establish the Main-Only Workflow Boundary

Status: complete

One protected verification workflow loads only from `main`. Its normal trigger
is a push to `refs/heads/main` and its manual trigger accepts only an exact
commit already reachable from protected `main`. No workflow subscribes to
`pull_request`, `pull_request_target`, non-`main` pushes, issue comments,
labels, or fork events. The admission job executes no checkout or
repository-controlled code and rejects foreign repositories, non-main workflow
refs, unsupported events, mutable revisions, branch-only commits, and
pull-request merge commits before its API request. It passes an immutable
revision and the product-provenance contract to a fixed runner group and label:

```text
NUCLEUS_PRODUCT_SOURCE_AUTHORITY=protected-main
NUCLEUS_PRODUCT_SOURCE_COMMIT=<verified full revision>
NUCLEUS_PRODUCT_SOURCE_REF=refs/heads/main
NUCLEUS_PRODUCT_PRODUCER_TRUST_DOMAIN=nucleus-builder
```

Collider requires a full lowercase commit, `refs/heads/main`, the
`protected-main` authority, and the `nucleus-builder` producer trust domain. It
rechecks `HEAD`, records the protected branch even when the revision is checked
out detached, rejects tracked or untracked dirtiness anywhere in the checkout
even when a product declares a narrower source closure, and refuses release
qualification without both protected-main provenance and nucleus-builder
production. A local invocation supplies none of these assertions and is recorded
with `local-development` authority and the `local-developer` producer trust
domain. The source-tree digest is independent of both provenance forms, so equal
source bytes reuse build work without making a local product releasable.

Automated checkout fetches complete history and tags, including submodules,
because dependency mirroring resolves version requirements against the
first-party submodules and each must carry the tag it resolves to. Shallowing
this checkout fails at resolution rather than at provenance.

Gate evidence: a non-documentation `main` push and an exact-`main` manual
invocation both reached
the M2 Ultra and passed provenance verification, with the recorded source
revision equal to the commit the event selected. The negative half holds by
construction and is verified live: the M2 workflow's only triggers are a
non-documentation `push` to `main` and exact-revision `workflow_dispatch`, so no
pull-request, fork, branch push, or documentation-only push can start it; the
separate GitHub-hosted documentation workflow accepts only `main` pushes that
touch Markdown, repository documentation text, or the layout checker; the
runner group reports `visibility: selected`, `restricted_to_workflows: true`, a
single selected workflow of `ci.yml@refs/heads/main`, and a single allowed
repository; and every M2 run recorded against the repository is a `main` push
or manual dispatch. Local probes rejected foreign-repository, mutable-revision,
and non-main-ref forms before any API request. A live branch or pull-request
probe would exercise GitHub's trigger evaluation rather than a Nucleus
contract, so none is required.


## Phase 3: Provision One Trusted Builder Identity

Status: complete

A hidden standard macOS account named `nucleus-builder` owns automated and
locally initiated execution on the M2 Ultra. It is not an administrator and has
no Secure Token, FileVault unlock authority, sudo path, remote-login
membership, interactive GUI use, iCloud account, personal Keychain item,
personal TCC grant, developer signing identity, or publication credential. The
interactive account installs or runs no Actions service.

The source boundary is an allow list, and the interactive home's mode is what
makes it one. macOS makes every local account a member of `staff` through a
well-known group GUID, so a private home cannot be expressed through group
membership: at the macOS default of 0750 the builder reads the entire home
through `staff`. Both traverse gates are mode 0700, leaving exactly two
`search` entries as the way in. `search` is execute-only, so neither the home
nor its source directory can be listed, and the checkout is read through its
ordinary other-readable mode. The builder holds a dedicated primary group,
which is what objects it creates are grouped by, but membership of `staff` is
not refusable on macOS and provisioning does not pretend otherwise.

Mode removes enumeration, not reachability: a traverse grant reaches any child
by name, so each sibling of the checkout carries an explicit deny, bounded at
one entry per top-level entry and reasserted every run. A sibling created
between two provisionings is reachable by name until the next run, and closing
that residual structurally means giving the checkout a parent directory that
contains nothing else.

No recursive pass over the working tree exists. A blanket per-file grant would
have to override every mode the developer deliberately restricted, which is how
owner-only local signing keys inside the checkout became builder-readable under
an earlier model. Generated Android signing and tooling state has since moved
to declared account-local storage, so the builder needs nothing from the
interactive checkout that is not source. Ownership denies the builder every
write, so the only explicit write entries are one inheritable deny on the
checkout root and a bounded scan closing world-writable objects package
managers leave behind. The boundary is a fixed handful of entries rather than
one per file, and it neither weakens with time nor grows with the tree.

The machine-wide runner and host-contract roots are absolute, whitespace-free,
and named once by the host contract. The Actions runner formats a `run:` step
into one command string that the process launcher resplits, so whitespace in
these roots reaches `bash` as separate arguments and every `run:` step fails
before its body executes. The work root carries the same requirement, because
step scripts are written to its `_temp`. `/Library/Application Support` is
therefore unusable for this role. The roots are
`/Library/Nucleus/GitHubActionsRunner` and `/Library/Nucleus/Builder`, and both
share one machine-wide parent so retirement removes installed state as a single
directory. The job checkout lives in builder-owned per-user storage outside
that parent, so retiring or upgrading the runner preserves a multi-gigabyte
recursive submodule checkout instead of forcing a full re-clone.

The host contract pins the Actions runner version, its exact arm64 archive size
and SHA-256, the runner group, label, name, service identity, account, group,
home, organization, repository, authoritative checkout, and machine roots. It
selects the macOS and Xcode major releases rather than exact beta builds,
because those build identifiers move under the host without changing what
Nucleus compiles against; the selected developer directory, the Swift compiler
it provides, and its testing macro plugin remain exact.

Provisioning that needs no privilege belongs to Collider. `collider provision
macos-builder prepare` acquires and verifies the pinned runner archive.
`commission` reconciles the workflow-restricted runner group, obtains a
short-lived registration token, invokes one root provisioning boundary, and
verifies the resulting registration, after verifying the canonical checkout,
executing user, complete archive, provisioning executables, and local account
and service state. It is named for the state it establishes rather than for the
privilege transfer inside it, and it converges rather than transferring once.
`retire` returns a provisioned host to the pre-artifact state commission resumes
from, deriving the installed machine root from the installed service rather
than from the contract so a host provisioned under an earlier root is retired
completely; recursive removal requires both a system Library location and a
root holding nothing but the two subtrees this provisioning creates.

The language boundary sits on the privilege boundary. Collider decides and
reconciles; every privileged mutation stays in a root-owned script it invokes
through `sudo`, because Collider rebuilds itself from the working tree when its
source fingerprint changes and must never do that as root. No control-plane
response reaches the logging runtime: the registration token is read straight
into memory and travels to the privileged boundary on standard input only,
never through argv, the environment, or the durable run log.

Commission is resumable across GitHub API failures. Fresh, pre-artifact,
unregistered, and registered local states each combine with exactly one
runner-group state and select provisioning or finalization without requesting
another token or replacing host state. A completed host finalizes again rather
than only verifying, because finalization converges on the host contract and
ends in verification, so machine state the contract later declares is installed
by re-running the commission. Every other partial pair, unexpected runner,
multiple runners, or mismatch between local and GitHub state stops for explicit
recovery. The probe deciding whether provisioning may
resume tests the builder home's owner and mode but not its group, because
provisioning is what assigns the group.

Support two manual paths through the same identity. GitHub manual dispatch uses
the protected workflow and clean builder checkout. A local invocation is
`collider` itself, which re-runs as the builder through a root-owned,
synchronous account-switching launcher accepting the canonical
authoritative-checkout path, typed Collider command words, and options from a
closed list. It grants no arbitrary shell and is not a daemon, worker protocol,
source copy, or remote-execution service. Launcher,
SwiftPM, package-resolution, generated-configuration, and host-acquisition
writes live in builder-owned declared storage rather than the source checkout,
and the effective source identity is revalidated before local outputs are
accepted.

Gate evidence: account and filesystem probes prove the builder lacks admin,
Secure Token, sudo, remote-login, GUI, TCC, Keychain, signing, publication, and
personal-home access; that it can read but not mutate the development checkout,
cannot list either traverse gate, and cannot reach unrelated interactive state;
and that the runner installation is root-owned with a builder-owned work root
outside it. Commission provisioned, finalized, registered, and verified the
runner, and protected-main verification then ran green on it end to end.

The gate items requiring an executed build move to Phase 4: effective-user and
Apple-container parity between automated and local invocations, a dirty-tree
build observing every declared working-copy change, and source mutation
superseding a run. The builder account's Collider storage is empty until Phase 4
performs its cutover, so exercising those against it would measure a
from-scratch materialization of the entire native dependency graph rather than
the contracts they state.


## Phase 4: Establish One Machine-Owned Build Store

Status: active

Execution identity and state location are independent concerns.
`nucleus-builder` is the only identity that executes build code, because build
code is native code and must not run where it can read personal data. Where the
state that execution produces lives is a separate question, and answering it
with an account home is what bakes a home-derived identity into every persistent
workspace name, splits the Apple-container service across two accounts, and
leaves the developer unable to read the records of builds initiated from the
authoritative checkout. Collider's retained build state is therefore
machine-owned, and no part of it lives in any account home.

`/Library/Nucleus/Collider` holds that state: the Apple-container application
root and its persistent volumes, downloads, SDKs, package and repository inputs,
compiler caches, build intermediates, task state, staged artifacts, the product
store, and run records. It is owned `nucleus-builder:nucleus-build-state`, mode
2750 with the setgid bit, so the builder writes it and the group reads it.
Local-development signing material is a builder-only subtree at mode 0700 inside
that store: the identity that executes is the identity that signs, and no other
account can read its private keys.

Commissioning provisions the store: the reading group, the four roots with the
setgid bit that keeps every object the builder creates in the group the
developer reads, the log root the developer reads without writing, the
signing subtree only the builder reads, and the developer's password-free
path to the launcher.

Two groups keep those facts separate. `nucleus-builder` remains the builder's
primary group and gates the runner registration credentials.
`nucleus-build-state` grants the interactive developer read access to run
records, logs, and finished artifacts without privilege, and nothing else. The
developer never writes the store, because the developer never executes build
code.

One Apple-container application root serves the host. `container system start`
takes an explicit application root, so the builder's service owns the store's
container root and the interactive account runs no container service at all.
The Actions listener is bootstrapped into the same builder user domain as that
service; a system-domain listener is invalid because launchd bootstrap
namespaces, not Unix credentials alone, govern access to Apple Container's XPC
endpoint.

The storage substrate does not change. Case-sensitive Linux workloads stay
inside sparse ext4 images on the default Data volume, reached as block devices.
Measured against a host directory shared into the guest, a block volume creates
ten thousand small files twelve times faster, sweeps their metadata ten to
twenty-five times faster, and deletes them twenty-four times faster, while bulk
sequential throughput is identical. Build work is metadata work, so a shared
host filesystem is not viable at the scale this repository builds, and no host
path is substituted for a persistent workspace.

Persistent workspaces remain one volume per component, target, and role. Two
containers cannot mount one ext4 block device read-write without corrupting it,
so a coarser volume would force independent component lanes to serialize on a
shared lock and would trade the machine's parallelism for nothing.

Volume capacity is not the control surface. An unclaimed ceiling on a sparse
image costs nothing, so the sum of declared capacities is not a budget and is
not managed as one. The control surface is the store's actual allocation against
the physical disk, which Collider does not currently report: most declared roots
answer that their allocation is not measured. Every storage root reports its
real allocation, a volume through one stat of its image and a host root through
its own accounting, so growth is observable long before it is a surprise.

Freed guest blocks return to the host. The runtime mounts an ext4 volume with no
discard option, so a workspace retains every block it has ever written even
after the files are gone. The block device supports discard and trimming a
volume returns its free space exactly, so reclamation is a declared operation
over persistent workspaces. It runs in a minimal maintenance container that
mounts one volume, trims it, and exits, carrying the single capability the
operation requires and no build input, build code, or network. No build
container carries that capability.

The interactive account's retained state was migrated into the store rather than
rebuilt, because the volume set was roughly nine-tenths live data whose
reconstruction cost is the complete native dependency graph. That migration was
a one-way pass over state that no longer exists in its previous shape, so it is
deleted rather than maintained. It moved each root by rename on one filesystem,
renamed every volume, rewrote each volume's recorded name, label, and source
path, and repointed every absolute symlink addressing a migrated root, the
container's default kernel and the staged native SDK include trees among them.

Persistent workspaces are owned by the build store rather than by a checkout.
The owner a volume name and label carry is derived from the store, so the clean
CI checkout and the authoritative development checkout resolve to one value and
select the same volume; without a store a checkout owns its own workspaces,
because nothing is shared. The owner stays a digest rather than being dropped:
volume names carry it, and two Collider domains sharing one container
application root — production and an integration test among them — would
otherwise collide on name alone while their labels disagreed. Dropping it would
also have been the larger change, because every existing volume must be renamed
either way.

Architecture residency is declared rather than incidental. Nearly every source
tree, output tree, and compiler cache exists once per supported architecture,
which is the largest single multiplier on the store's size. Each target's
retention states whether its state stays continuously resident or is
materialized on demand, so residency is a recorded decision rather than a
consequence of whatever was built last.

The interactive developer initiates a local build by running `collider`. One
store admits one writer, so a command that executes a task graph must run as the
builder; which commands those are is Collider's own knowledge, and it re-runs
itself as that identity rather than refusing and naming a second command for a
person to retype. The switch is announced on standard error every time, because
an identity change the operator cannot observe is worse than one they perform.
Inspection and dry runs do not cross, and stay in the developer's account.

The crossing goes through one root launcher reached without a password: one
sudoers entry admits exactly `/usr/local/bin/nucleus-builder-run` for that
account. What crosses is typed rather than passed through. The launcher accepts
the canonical authoritative checkout, command words matching a pattern that
cannot express a path, an option, or a shell metacharacter, and options from a
closed list each carrying its own value pattern; it grants no shell. That is
what keeps a password-free grant from becoming a way to run something else as
another identity, and it covers the command tree without the launcher becoming a
second command surface that has to grow whenever Collider does. An option
outside the list refuses rather than being dropped, because a build that
silently ignored `--rebuild` would answer a question nobody asked. The identity
it runs code as has no sudo, no keys, and no access to the interactive home, so
the entry lowers privilege rather than raising it.

Every supported run reuses this state. Exact source, submodule, toolchain,
configuration, platform, and semantic input identities decide whether an action
is current. The checkout path, invocation source, GitHub run identifier, and
choice between automated and manual initiation do not create different cache
identities. A changed semantic input invalidates only its affected action
closure.

Store debug and release state in the same machine store with explicit
configuration identity. Configuration-independent acquisitions, toolchains,
SDKs, source volumes, OCI images, and safe compiler-cache entries are shared.
Debug and release objects, SwiftPM products, CMake or GN output directories,
staged products, task records, and artifacts remain configuration-distinct.
Where an underlying build tool cannot safely keep both configurations in one
workspace, add the configuration to its persistent-workspace role or internal
directory instead of cleaning the other configuration.

Preserve downloads, staged SDKs, OCI images, persistent source volumes,
architecture-specific build workspaces, SwiftPM intermediates, and compiler
caches across runner jobs and manual invocations. Clean only the checkout work
directory, job temporary state, expired run history, and storage selected by
Collider's declared retention policies. Do not pass `--rebuild`, erase
persistent workspaces, recreate the Apple-container application root, or wipe
the store as routine pipeline setup or teardown.

The machine-wide execution lease is in place ahead of the store. Provisioning
installs one root-owned lock file inside a root-owned directory, so the
interactive account and `nucleus-builder` lock the same inode, neither can
replace it, and neither reads the other's storage to find it. Automated builds,
manual shared-cache builds, ordinary developer builds, cache maintenance, and
Apple-container mutation acquire it; dry-runs and inspection do not. One task
graph uses the M2 Ultra at a time while the admitted graph retains its internal
component and architecture concurrency. A blocked invocation renders the account
and run holding the lease, so a build waiting behind the other account is
distinguishable from a stalled command.

No build writes the checkout it reads. Generated sources were the last
construct that did: generation wrote its result beside the sources, so the
build that produced them could not run as an identity holding the checkout
read-only. Generation now writes the build store, a verification task in each
owning component's test lane proves the committed copy still matches, and
`collider adopt <component>` is the one supported way the store's output enters
the checkout. Generation and adoption run as different identities by
construction, because the builder may not write the checkout and the developer
may not write the store. Gradle's Android outputs and project cache moved out of
the checkout the same way, leaving the tree writable only by the account that
owns it.

Placement roots are declared so that where the host keeps things cannot reach
an identity, and the checkout is such a root: the CI checkout and the
authoritative checkout hold identical source at different paths, and an
identity that records which one it was compiled from shares nothing with the
other. SwiftPM task identities, host scratch directories, and container build
workspaces resolve through the declared roots, and a symbolic link's target
resolves as the path it is rather than as an opaque string.

Compiled output must not record where its sources were either, or two builds of
one source are not interchangeable however equal their identities claim to be.
Every Swift and Clang compilation maps the declared roots out of the paths it
records, using the same roots identity resolves through so that the two cannot
disagree about what counts as placement. A representative object went from 139
recorded checkout paths to 17.

What survives is one record of each translation unit's own path, and it
survives because the build system passes source files absolutely: compiling the
same file by a relative path records nothing, and by an absolute path records it
once, which is exactly what a compiled object here contains. No mapping flag
reaches it. A file carrying test declarations repeats it once more per
declaration, because that macro expands the path into an ordinary string
literal before the compiler could recognize it as a path.

Two builds of one source are therefore functionally interchangeable but not
byte-identical, and the difference is a provenance record naming a checkout that
exists on the same host. Both mechanisms are interim: rewriting a path out of an
identity and mapping one out of debug information correct a leak that execution
creates upstream, which is why they cannot reach that last record. The
[placement-independent build plan](placement-independent-build-plan.md) removes
the leak instead, by giving every build tool one canonical path and no host
path, and deletes both corrections rather than maintaining them. Container mount
targets keep repeating the host path until it does, because canonicalizing that
identity is what asserts an interchangeability the artifacts do not yet have.

This phase carries the remaining Phase 3 gate items that require controlled
executed-build comparisons. Automated execution against the machine store is
now established. A controlled local `test core` run captured a dirty NucleusUI
source tree, compiled from that capture while the checkout changed, revalidated
the exact source closure it consumed, and terminated as `superseded` in durable
run `2026-08-29T17-58-53.907Z-422`. The temporary source change was removed.
Automated-to-local reuse is established; local-to-automated reuse on an
identical effective source remains.

The first automated build lane is deliberately bounded to the ordinary
`collider build all` catalog entrypoint. Its first watched successful run built
both Linux architectures from the clean checkout: 43 tasks reached terminal
success, with 4 current and 39 executed, and the GitHub job completed in
32m53s. The runner and Apple-container service shared the builder user launchd
domain throughout sustained concurrent container work; the native-builder task
that previously failed at XPC lookup completed and published its output.

That first run established execution but did not close the second-checkout
experiment: it introduced immutable fork revisions and followed a deliberately
superseded local diagnostic rather than a completed source-equivalent warm run.
The subsequent automated sequence proved that product provenance and an
unrelated repository commit no longer invalidate compilation state. The local
follow-up then isolated invocation control state, and that state is now absent
from task environments. The clean-checkout transition completed all 54 selected
execution tasks under those corrected identities. A source-equivalent local run
completed, but the following automated plan selected the prior CI identity for
35 tasks; the run was cancelled before repeating the full graph. Comparing the
two plans isolated a physical checkout path in environment values and host
SwiftPM arguments, which now resolves through the declared placement map. The
next local-to-automated pair establishes these corrected identities and measures
the placement gate.

Attempting that pair on 2026-09-08 found it blocked, and not by identity.
`core.sources` is declared to run every time and reconciles Skia's DEPS
externals by writing into the checkout -- `git remote set-url` on each external
whose checkout is not already exact. The authoritative local checkout is owned
by the interactive account, and a command that executes a task graph re-enters
as `nucleus-builder`, so the write fails with `could not lock config file
.git/config: Permission denied` and the run ends at 11 of 135 tasks. Every
selection whose closure reaches the Linux lane includes that task, so no
narrower local production avoids it.

The reconciliation is conditional, which is why this is not continuously
visible: while the externals are exact the task writes nothing and a local run
proceeds. Once they drift -- here `angle` is absent and two others sit at
revisions DEPS does not name -- the local run fails permanently, because the
identity that could reconcile them is the one that cannot write the tree they
live in. Closing this gate therefore needs either the builder given write
access to the authoritative checkout, or a verification that does not mutate
the tree it verifies.

The second is now what happens. `core.sources` materializes the forty-eight
pinned checkouts under the build cache, and reads the checkout only for `DEPS`
and the file that disables reconciliation. Nothing that consumes them copies
them back: Skia's own build finds them at `/src/third_party/externals` through
a share nested inside its read-only source share, and the Linux lanes that
compile against Skia's headers name the materialized root in their search paths
and attach the three checkouts those paths reach. Materializing where Collider
can write also removes a silent hazard the checkout version carried, in that a
verification whose reconciliation succeeded left the tree it verified modified.

Tests, packaging, and package lifecycle qualification now run in the
protected-main sweep. Source-free package-store qualification has also passed
locally; native/hardware qualification and delivery remain pending.
The separate two-ordering reuse gate is complete, with its task counts and
product-store byte-agreement evidence recorded in the placement-independent
build plan.

Read-only commands no longer create durable run records, reconcile abandoned
builder runs, create task-state directories, or persist planning digest indexes.
A dry task plan, ordinary cache status, doctor report, graph, log, or run
inspection stays in the invoking account and only reads the shared store. A
regression test executes a digesting dry plan against a non-writable state root.
Commands that enter the builder identity own durable history and its retention.
This removes the former state in which an interactive dry run could create a
developer-owned record or mutate builder-owned planning state; it also makes the
plan's read-only interactive boundary true by construction rather than by
permissive directory modes.

That boundary reached the verification lock last. `verify` exempted a dry plan
from it, while `test`, `check`, and `benchmark` took it unconditionally, so
planning one of those from the interactive account failed on a builder-owned
lock instead of answering. Whether a command serializes against other
verifications is now declared beside its admission and its run recording, and
the lock is taken around the command rather than inside it, so no dry plan of
any of the four reaches for it.

The clean checkout resolves every URL-based forked SwiftPM dependency from its
public immutable revision, which equals its gitlink commit. Checkout-local
submodule repositories are not package remotes: Actions guarantees the gitlink
tree, not the complete repository state Git serving requires. No dependency
resolution requires a mutable branch ref or state retained by an earlier runner
job. The only SwiftPM mirror rule is checkout-independent and checked in at each
package root, so the launcher does not generate or repair configuration on a CI
run.

Verify the store's ownership, mode, and group access from both accounts before
any state enters it, and verify the builder reads every migrated volume and
artifact root before the interactive copies are released. The store is
unreadable to the interactive account, so a permission fault found afterwards is
diagnosed without access to the state it concerns.

Gate: an automated build followed by a local build of identical effective source
and configuration, and the reverse ordering, reuse the same action outputs,
SDKs, images, compiler caches, and persistent workspaces; automated and local
invocations report `nucleus-builder` as their effective user and the same
Apple-container application root; the interactive account runs no container
service, reads run records and artifacts, and writes nothing in the store; every
storage root reports its actual allocation and the store's total is observable
against the physical disk; trimming a workspace returns its free space to the
host while no build container carries the trim capability; every migrated volume
matches its declaration and the previous location holds no retained state; a
dirty-tree build observes every declared working-copy change and source mutation
during execution supersedes the run; every component that commits generated
sources verifies them without writing the checkout, and adoption is the only
path that updates the committed copy; a dirty build followed by committing the
identical tree does not compile identical source again; debug and release
coexist without collisions or mutual cleaning; neither ordering performs a clean
rebuild; a semantic source or configuration change invalidates only the expected
closure; concurrent invocations serialize; a local build starts without a
password prompt while a direct interactive-account build refuses; and deleting
runner work directories leaves the retained build state intact.

## Phase 5: Enforce Account, Credential, Network, and Recovery Boundaries

Status: active

The builder identity, read-only source view, machine store, runner credentials,
container service, watchdog, and root-owned launch descriptors are installed
and checked before every protected-main graph. A root boot coordinator creates
the builder user domain when no interactive login has done so, starts the Apple
Container API there, and exposes the runner only after the API is healthy. It
does not restart the service while a Runner Worker is active. Finalization and
`collider doctor ci-macos-builder` prove the installed descriptor, executable,
arguments, interval, ownership, account separation, and service health. A real
host restart, container-network denial, and quarantine/recovery exercise remain
before this phase is complete. The root-owned quarantine command now writes a
persistent fail-closed marker before stopping the runner, watchdog, container
service, and every builder-owned process. The local launcher and boot
coordinator refuse trusted execution while that marker or a symbolic link is
present; finalization, provisioning, registration, and runner installation also
refuse it. There is deliberately no in-place unquarantine path: retirement and
recommissioning remove and reconstruct the machine state, while read-only
runner inspection and archive acquisition remain available for diagnosis.
Finalization installed that boundary and the revised coordinator contract on
the M2 Ultra; `collider doctor ci-macos-builder` then proved the installed
root-owned files identical to the checkout, the marker absent, and every host
prerequisite satisfied. Finalization's hostile probes already prove that the
builder cannot enumerate or read the interactive home, SSH state, unrelated
source, signing identity, publication state, or sudo authority, and that it can
read but cannot mutate the authoritative checkout or machine contract.

The builder's `PATH` names only system and builder-owned directories. The
runner's `.path` was captured from whichever shell configured it and carried the
interactive account's `~/.local/bin` and an ephemeral per-shell fnm directory
with it. The builder cannot read either, so every executable resolution logged a
permission error before falling through to the real one, and the separation
rested on those directories' mode bits rather than on the builder's own
configuration. `collider doctor ci-macos-builder` now rejects any `PATH` entry
under a home directory other than the running account's, so the host contract
states the invariant directly. The hostile probes remain necessary and
insufficient for it: they establish what the builder can reach, not what it is
configured to look for.

Keep all build and qualification credentials read-only and job-scoped. The
builder cannot read personal homes, attach to personal agents, hold a release
signing or code-signing identity, reach publisher credentials, or deploy
infrastructure. The local-development signing material it owns signs
development images only and confers no publication authority. Host-side
acquisition reaches only the public origins required by the pinned source and
dependency graph. Apple containers retain the host-only network with DNS
disabled and receive only already acquired inputs.

The runner and the container service take the standard QoS class, not the
background one. `ProcessType` decides the class every process a launchd service
spawns inherits, and on Apple Silicon that decides which cores they may run on:
`Background` confines them to the efficiency cores. It did. The same test bundle
took 534.9 seconds under the runner and 127.8 seconds from a shell on the same
machine, as the same account, with nothing else executing -- and the ratio held
uniformly across every test in the bundle rather than concentrating anywhere,
which is what distinguishes a machine running the work slower from the work
being slower. The watchdog and the boot coordinator stay in the background
class; they poll and start services rather than build.

Host SwiftPM scratch is per checkout; the container workspace is shared. Task
identity resolves paths through the declared roots, so a build is identified by
what it built rather than by where the source sat, and an artifact produced in
one checkout is reusable by the other. A SwiftPM scratch cannot be shared on the
same terms: SwiftPM records absolute source paths in its incremental state, so a
scratch written by a checkout at one path is rebuilt from nothing by a checkout
at another. There are always two -- the builder may read the authoritative
checkout and not write it, so CI materializes the revision it verifies into its
own -- and they were alternating through one scratch at 437 seconds a time. Each
now has its own directory, declared as the placement root `swiftpm-scratch` so
both canonicalize to one name and identity still cannot tell them apart. The
container case keeps one workspace, because there the checkout is mounted at a
canonical path and the two genuinely are one path to SwiftPM.

Declaring a root inside another root makes the prefix mapping order-dependent,
and the two compilers resolve that order in opposite directions. `swiftpm-scratch`
sits under the build root, and without a machine build store the build, artifact,
and identity roots all sit under the cache root, so more than one mapping matches
the same file. Swift applies the first mapping that matches and Clang the last,
measured against the pinned toolchain, so a single emitted sequence is wrong for
one of them: in name order the build root reached the scratch first and Swift
recorded it as `/nucleus-build/swiftpm/<digest of the checkout path>`, putting the
checkout back into compiled output that the mapping exists to keep out of it. Each
compiler's flags are therefore ordered so the most specific root wins for that
compiler. The ranking is containment rather than path length, because length is
itself placement -- the authoritative checkout's cache path outruns its workspace
path while the runner work tree's workspace path outruns both, and ordering by it
emitted one revision's flags in two sequences and lowered it to two identities.

Nothing in the store may outlive the builder's ability to collect it. Content
staged out of the authoritative checkout arrives carrying that tree's
inheritable entry denying the builder write and delete, and a copy that
preserves it strands the result permanently: removal is refused to the builder
because the entry names it, and to everyone else because the builder owns the
directory. Staging copies without the source's access-control list, and removal
clears an entry that refuses it, so an access decision about the source tree
never becomes a property of an artifact.

Treat every builder cache, workspace, image, checkout, staged artifact, and run
record as reconstructible project state. Never place a personal secret,
publication credential, release signing key, browser profile, private unrelated
source, or authoritative document in the build store, the builder account, or
their backups.

On ordinary failure or cancellation, Collider finalizes the run, terminates its
containers, and preserves valid incremental state. On suspected compromise,
unexpected persistence, account-boundary failure, or cache-integrity failure,
quarantine `nucleus-builder`; prevent CI, manual trusted builds, signing, and
publication; preserve diagnostics; then recreate its checkout, the machine-owned
build store, runner, service, and caches from declared inputs. If a kernel,
firmware, hypervisor, or privileged host-service escape is suspected, recover
the entire M2 Ultra before restoring personal or release authority.

Gate: hostile probes executing as the builder cannot read the interactive home,
credentials, signer, publisher, private network services, or unrelated source;
containers cannot reach an external network; ordinary failure preserves valid
warm state; and a forced quarantine prevents subsequent trusted execution until
the declared recovery gate completes.

## Phase 6: Define One Complete Verification Graph

Status: active. The host-contract, provenance, build, test, and Linux-runtime
packaging lanes run as one prepared `collider verify all` graph on protected
main, and their evidence outlives ordinary local work. Source-free package-store
qualification is implemented and passed protected-main
[run 47567912765](https://github.com/nucleus-os/nucleus/actions/runs/47567912765)
for both architectures.
Native/hardware qualification and delivery remain pending.

Gate evidence: [protected-main run 33831059003](https://github.com/nucleus-os/nucleus/actions/runs/33831059003)
verified revision `f1fa6fcbea5a471386661c7937326ad82aed2fcd` with 102 clean
tasks, 30 executed tasks, and no failures. Both architectures' native package
cohorts and package lifecycle qualification completed in the same graph.

Packaging is requested by the same function that requests building and testing,
last, because it consumes what they produce. It carries the browser prerequisite
check explicitly: that check answers only to a selection naming the browser, and
a verification names everything, so the graph would otherwise skip a
prerequisite the packaging lane depends on.

Adding it takes the graph from 55 tasks to 148 -- the runtime artifact, the
browser and Chromium construction beneath it, both architectures' package
payloads and adapters, and the cohorts. The first sweep to run it pays for all
of that at once.

Adding it found what a build-only graph had been hiding. Neither staged native
SDK could be read where it is used: the render SDK and the React Native SDK
between them named this host's absolute paths across eighteen links, for headers
consumed only inside containers, where the checkout is mounted at its canonical
location. Every link resolved where it was written and dangled where it was
read, and the only targets compiling through those headers are tests, so nothing
ever reported it.

Naming links canonically was not the whole fix, because a symlink output was
validated by resolving it, which rejects a correct link at the host that stages
it. A symlink whose target belongs to its consumer is now its own output
contract, asserting that the output is a link without following it.

This is the same defect class as the placement leaks in the identity work and it
survived all of them, because a link's target is a payload byte rather than an
identity input.

A run record now states the authority that produced it, and retention windows
the two authorities separately. Verification evidence was previously reclaimable
by ordinary local building within a single day, which would have made a red
`main` push unreconstructible precisely when its record mattered; a run that
claims an authority must claim the whole contract, so a half-configured runner
is refused rather than recorded as local work. Listings name the revision each
verification run covered, and the workflow's closing step names the records this
revision produced, because the durable evidence is the builder-owned record
rather than the GitHub job log.

The packaging and qualification lanes could not be planned at all. Every
container path they named was this host's own: mount targets, working
directories, and command arguments alike, across the runtime artifact, six
package payloads, nine adapters, the control payloads and adapters, the cohort,
and lifecycle qualification. The benchmark and thread-sanitizer lanes named
their built executable by its host path through one shared execution helper,
which also named it somewhere the container does not mount it. Both classes
existed because identity is encoded only for the lanes someone runs, and no
automated run had ever selected these.

Planning every publicly reachable request is now a test. It is the only thing
that observes a lane nobody invokes, and it found the benchmark and sanitizer
leaks immediately after the packaging ones were fixed. Identity encoding names
the roots that leaked and the components carrying them, and planning names the
input a digest failed on, because the previous failures reported neither and a
lane is otherwise bisected by hand.

Running the packaging lane, as opposed to planning it, requires an Android
package input. Its materialization was the one Android step nothing had
containerized: it declared native Linux execution, and the planner admits a
native action only on a runner whose operating system matches, so the macOS
builder could not schedule it at all. Nothing else about it was host-specific.
It now reaches the builder image the way the runtime publisher does, through a
small Linux tool that re-enters the same action inside a container, and it is
told which architecture it packages for rather than reading the architecture of
whatever runs it.

That change is what exposed a deadlock in the read-only checkout boundary. The
host graph resolver solved dependency versions itself, so any manifest change
made SwiftPM rewrite `Package.resolved` — which the builder may not do, in a
checkout it may only read, while the account that owns the checkout may not
write the builder-owned resolution cache. Neither identity could resolve. The
resolver now uses the pinned closure, which is authoritative; changing a
dependency is an explicit update to the pin rather than a side effect of
describing a graph.

Both Android products and their package inputs are now produced by the ordinary
graph. Phases 1 through 5 of the
[Android architecture parity plan](android-architecture-parity-plan.md) are
complete, and protected-main run 33831059003 qualified both complete package
cohorts. No Android input is supplied by path. Physical arm64 guest acceptance
remains in that plan's Phase 6 and does not imply missing package production.

The package qualifier now resolves exact artifact and provenance coordinates
from the product-store receipt. Stored cohort manifests bind every member's
manifest, archive digest, and provenance; archive validation reads the stored
package bytes before the synthetic install/upgrade/downgrade/remove fixtures
execute. Its container receives only the read-only product store, receipt,
exported qualifier tools, builder identity, and bounded report output. It
inherits no source, producer publication, SwiftPM overlay, or compiler-cache
mounts. Reports bind the cohort and each member to both artifact and provenance
identities. Host regression coverage deletes all producer files before resolving
all three package families and rejects corrupted archives, incomplete receipts,
wrong architectures, and substituted provenance. RPM/pacman query databases
and Arch metadata extraction use caller-declared scratch directories:
qualification uses temporary storage, and assembly uses its bounded writable
output. Archive inspection never needs a write beside a stored package.
Six focused tests in `collider` and sixteen product-artifact tests in
`collider/engine` pass.

Gate evidence: local packaging run `2026-09-11T16-12-48.453Z-40899` succeeded
with 119 reused tasks, 12 executed tasks, and no failures. Debian, RPM, and Arch
reports for both architectures bind all six package members and their cohort to
exact artifact/provenance coordinates and record all six fixture lifecycle
operations. This accepts the package-store isolation increment; it does not
claim native hardware or protected-main release qualification. A preceding
attempt crashed in the pinned SwiftPM host's `libdispatch` during qualifier
build planning; an unchanged retry passed. The crash remains a toolchain
reliability observation, not a packaging fix.

The remaining work in this phase also includes the declared native and hardware
qualification records and delivery admission. Synthetic lifecycle fixtures are
not installation qualification of final version-bearing package bytes. Signed
cohort finalization and publication belong to the package distribution plan;
their consumers require exact artifact and reproduction evidence.

Define the required verification graph once as a sequence of existing Collider
commands. Automated `main`, GitHub manual, and a local request for the complete
CI-equivalent graph execute that exact sequence. Ordinary local build and test
requests select components and debug or release configuration from the same
catalog; they do not define a second dependency graph. Do not add `collider ci`,
duplicate component dependency logic in YAML, or create a reduced CI profile.

Add one typed `debug` or `release` build-configuration selection to the existing
build and test entrypoints wherever both configurations are meaningful. Keep
the graph's current opinionated defaults. The production verification graph
declares its exact required configuration for each product and test lane rather
than inheriting a local default or accepting arbitrary compiler flags from
workflow input.

The graph includes:

- host and toolchain doctor contracts;
- local native-builder construction, including the pinned, offline
  SwiftPM/SwiftBuild overlay build;
- complete repository build and test lanes for every supported target
  architecture;
- Swift SDK, native SDK, Android, Chromium, CEF, compositor, shell, and browser
  artifact construction selected by the ordinary build graph;
- artifact linkage, dependency-closure, ABI, packaging, and consumer
  validation;
- publication of every transferable product through
  `LocalProductArtifactStore`, followed by qualification from a source-free,
  cache-free store view rather than a producer workspace or loose envelope;
- translated x86_64 execution checks where they provide build confidence;
- native Linux and physical GPU/DRM qualification on their declared
  self-hosted capability runners; and
- preservation of Collider run records, task logs, immutable artifact
  manifests, and qualification records on failure and success.

All invocation sources produce the same task identities and artifact coordinates
for the same effective source, configuration, and semantic inputs. A local debug
build can reuse configuration-independent state from release and warms the
debug-specific state later consumed by a matching CI lane. A local release build
of the same source warms the release-specific state directly. Ordinary local
and protected-main verification packaging uses the content-derived
`0.0.0-dev.<digest>` version. Nightly finalization consumes successful qualified
`main` payload artifacts and a reservation bound to that exact revision,
produces the public `YYYY.MM.DD.N` package bytes without source compilation, and
qualifies those final bytes. Delivery consumes the resulting signed artifacts
without rebuilding, resigning, or renumbering them.

Gate: automated and local planning of identical effective source and
configuration produces the same task identities, cache hits, and artifact
identities; debug and release select distinct configuration-specific products
while sharing configuration-independent prerequisites; only the complete
protected-`main` graph can request release qualification; every qualifier
resolves its exact immutable input from the local product store without source
or producer-cache access; no build path publishes externally or signs; nightly
finalization accepts only an immutable reservation bound to the same exact
revision and inputs; and delivery performs no compilation, package assembly,
signing, or version allocation.

## Phase 7: Cut Over Main CI/CD

Status: active. Protected-main pushes containing a non-documentation change
share one concurrency group and a newer admitted revision cancels a superseded
run. Documentation-only pushes use a separate GitHub-hosted workflow and never
enter M2 admission. Signal forwarding reaches live child process groups
synchronously, a watchdog recovers a connected-but-deaf listener, and a root
boot coordinator restores the builder-domain container and runner services
without an interactive login. Protected-main supersession is accepted;
host-restart acceptance remains pending. A dispatch keeps its own per-revision
group, so it is neither cancelled by the tip nor able to cancel it, and it
remains how a revision a supersession skipped gets verified.

A controlled local cancellation reached an active Linux Swift package test,
forwarded the interruption to its child process group, recorded durable run
`2026-08-29T18-05-30.774Z-3325` as `interrupted`, and left no builder SwiftPM,
Swift test, or Collider child alive. The complete macOS builder doctor contract
passed immediately afterward.

Supersession is now accepted on the control plane the controlled cancellation
could not reach. On 2026-09-07 a push admitted `630846ed` while the sweep for
`4cc7a7d6` was sixteen minutes into its graph. The superseded run was created
at 21:37:40Z, the superseding one at 21:53:17Z, and the superseded one
concluded `cancelled` at 21:53:48Z -- thirty-one seconds -- so the concurrency
group cancels rather than letting two sweeps contend for one admission.

What the acceptance rests on is not that GitHub cancelled a run but what the
machine was left holding. Collider recorded the superseded sweep as
`2026-09-07T21-39-44.525Z-40521 interrupted`, distinct from `failed`, and the
superseding sweep took admission at 21:56:19Z and completed `succeeded` with no
container reclaimed and no intervention. A local `test source-image`
interrupted in the same minute recorded
`2026-09-07T21-42-37.671Z-43210 interrupted` as well, so an interactive run and
an automated one leave the same evidence and neither strands the admission the
next run needs.

Host-restart acceptance remains, because it exercises the launchd control plane
rather than GitHub's and needs the machine actually restarted.

Reading the interrupt path suggested cancellation was already clean, and
exercising it showed otherwise. Collider exits and the kernel releases both the
machine admission and the per-run lease, because each is a lock on an open
descriptor; a later run then reconciles a record whose lease no longer exists
into an interrupted one rather than inferring liveness from a timestamp. But the
build itself survives. A cancelled `test all` left `swift-test` running with no
parent, in its own process group, for as long as it was allowed to: the run
record stayed at `executing 0/14` naming a `hostExclusive` task, and only a
manual kill across the account boundary ended it. Cancellation that releases the
admission while the work continues is worse than the queueing it replaces,
because the replacement starts immediately and two graphs then share one store.

The forwarding existed and could not run in time. A child is placed in its own
process group, which is what keeps a signal aimed at Collider from reaching it
and leaves the forwarding as the only path that does, and that forwarding was
sent through an actor: the signal handler scheduled a task and returned. A
process being torn down is not guaranteed to run one, so the single action that
had to happen before death was the one deferred past it. The handler now signals
every live process group before it returns, reading them under a lock rather
than by suspending, and escalates on a second signal without consulting the
actor either. What remains outside this is a Collider killed outright, which no
handler of any shape can answer; recovering from that needs a later run to
reconcile process groups a dead run left behind, as it already reconciles the
record.

The same cancellation wedged the runner. Its listener logged that it would
continue with a new status, scheduled a backoff retry, and never issued it; the
process stayed up, so nothing exited and launchd had nothing to restart, and a
queued job waited ten minutes against an idle machine until the service was
kickstarted by hand. An idle runner and a deaf one are indistinguishable from
outside, which is why nothing detected it. The distinguishing fact is the
socket: a healthy listener holds an open connection to GitHub whether or not it
has work, because it reaches the next message by long poll. A watchdog installed
beside the runner checks exactly that, restarting the service after several
consecutive checks find no connection, and never while a job is executing.

Wanting a newer runner then found that no supported way to install one existed.
Provisioning is a first installation and refuses a host that already holds
runner state, because registering again over a live runner is how a machine ends
up with two identities; retirement is its inverse and removes machine-wide
builder state wholesale. Neither is an upgrade, so an already-provisioned host
could only move between pinned versions by unregistering a working runner. Worse,
retirement could not complete here at all: a machine root may hold only the two
subtrees provisioning creates, this host's root holds the build store and the
checkout as well, and the refusal came after the sudoers grant, the launchers,
and the service descriptors had already been removed. That check now runs before
anything is removed, which is the same defect and the same repair as the
container guard above.

An update needs neither identity. Registration lives in dotfiles the release
archive does not contain, so replacing everything the archive does provide
leaves the runner registered as itself. The updater stages the new tree beside
the old one, copies the registration and the diagnostic history across, swaps
the two, and keeps the previous installation until finalization and verification
both pass, so a failure is a rename back rather than a re-registration.

Copied rather than moved, and that distinction is the whole of the rollback.
Moving them leaves the retained tree missing the files that make it a runner, so
restoring it destroys the only copy of a registration that exists nowhere else
and leaves binaries that cannot authenticate against a server-side runner that
will never come back online. That is not a hypothetical: the first version of
this moved them, its finalization failed, and the rollback lost the credentials.
The rollback now also refuses to discard the staged tree unless the retained one
is complete, because a rollback that cannot restore is not one.

Registration can be lost by other means and provisioning cannot repair it, for
the same reason it cannot upgrade. Re-registering in place replaces the server's
record of this runner with a new credential for the same identity and changes
nothing else, so a host whose credentials are gone recovers without being
retired.

Two versions drift independently and are repaired by different acts, so the
check reports them separately. An installed runner behind the pinned contract is
fixed by installing on this host; a pinned contract behind upstream is a source
change and a commit. Reading the installed version does not execute the runner,
which would need the builder's own privileges because it writes a diagnostic log
as it starts, so anyone may ask what this host has.

The rest of this phase is pending.

Remove the GitHub-hosted pull-request job. Install the protected main-only
workflow, M2 Ultra runner, native qualification routing, successful-run
artifact retention, and protected delivery consumers.

Workflow YAML owns only supported event selection, preflight validation,
checkout, runner capability, Collider setup, command invocation, timeout,
concurrency, and preservation of run and artifact references. It contains no
package-manager commands, component dependency graph, build flags, retry
policy, cache wiping, or artifact layout knowledge.

Use one GitHub concurrency group for protected `main` build verification. A
newer admitted revision containing any non-documentation path cancels a
superseded queued or running revision; Collider performs cooperative
cancellation, cleanup, run finalization, and admission release without deleting
valid persistent state. A documentation-only push never creates that workflow
run. Its dedicated GitHub-hosted workflow validates documentation layout under
a distinct concurrency group and never requests the M2 runner. GitHub manual
reruns and locally initiated branch, dirty, debug, and release builds join the
same machine admission and cache domain without becoming CI events.

Nightly finalization accepts only exact artifacts and qualification records from
a successful supported `main` run plus an immutable version reservation bound
to that revision. It produces the final signed, version-bearing cohort without
source compilation or external publication. Delivery accepts only that exact
finalized cohort. A branch artifact, pull-request artifact, locally dirty
artifact, failed or superseded run, missing reservation, or mismatched binding
cannot enter signing or publication.

Gate: a non-documentation `main` push and authorized `main` rerun execute the
complete graph on the M2 Ultra with warm-state reuse; a documentation-only push
runs only the layout check and does not cancel an active M2 build; a mixed push
runs both workflows and supersedes the older M2 build; branch and pull-request
activity schedules no build; a deliberately misrouted invocation fails before
checkout; and only a successful exact-`main` artifact cohort can receive a
nightly reservation, reach finalization, and then reach delivery without
changing its reserved version.

## Phase 8: Complete Acceptance

Exercise `main` pushes, same-revision reruns, owner manual dispatches, local
clean-main builds, local branch builds, modified and deleted tracked files,
non-ignored untracked files, dirty submodules, debug and release selection,
cancellations, runner restarts, host restarts, and superseded revisions.
Exercise remote branch pushes, pull requests, forks, mutable refs, pull-request
merge revisions, foreign repositories, and modified workflow callers. Prove
that local source executes only after interactive initiation and that only exact
protected `main` revisions reach automated checkout, release qualification, or
delivery.

Reserve multiple nightly versions on one UTC date, cross a UTC date boundary,
retry the same reservation, abandon one reservation, and race concurrent
reservation requests. Prove `YYYY.MM.DD.N` remains unique and monotonically
ordered, retries are idempotent, abandoned values are never reused, package
families agree on ordering, and finalization and delivery reject every
revision-to-version mismatch.

Run one declared cold reconstruction to prove reproducibility. Then run the
complete graph warm through automated and manual paths in both orderings. Prove
that the same configuration reuses downloads, images, SDKs, native build trees,
SwiftPM intermediates, AOSP and Chromium source/output volumes, and compiler
caches, while semantic changes invalidate only the expected task closure.
Build a dirty tree, commit that identical tree, and prove the later `main` build
reuses its compilation state while emitting new protected provenance. Alternate
debug and release builds and prove their configuration-specific products remain
simultaneously valid.

Request automated, local manual, remote-development, and cache-maintenance work
concurrently. Prove the machine-wide admission lease allows one task graph to
execute while preserving the admitted graph's internal concurrency. Restart
the runner and Apple-container login service and prove the same persistent
workspaces remain available.

Attempt personal-home traversal, Keychain access, SSH-agent use, TCC-protected
data access, sudo and admin operations, signing, publication, deployment,
private-service access, runner reconfiguration, and delivery substitution from
builder code. Each attempt fails at the declared boundary. Then simulate cache
integrity failure and prove quarantine blocks all trusted consumers until
recovery completes.

Finally, publish an immutable GitHub Release and signed repository snapshot from
existing qualified `main` package objects and prove that publication performs
no compilation, package assembly, cache lookup, or artifact substitution.

Gate: Nucleus has one self-hosted `main` CI/CD lane on the required M2 Ultra;
automated main and locally initiated clean, branch, dirty, debug, and release
builds use one persistent Collider cache; unsupported remote revisions fail
closed; local non-main artifacts cannot acquire release authority; the builder
account remains separate from the personal account and delivery identities;
warm reuse is the routine path; and recovery, not every pipeline, owns clean
reconstruction.

## Explicit Non-Goals

- Do not run CI for branch pushes, pull requests, forks, issue comments, labels,
  or pull-request-associated events in this phase.
- Do not use GitHub-hosted runners as a fallback or preliminary tier.
- Do not let remote branch, pull-request, fork, or mutable-ref activity invoke
  the builder merely because locally initiated branch and dirty builds are
  supported.
- Do not qualify, sign, publish, or deploy a locally dirty or non-`main`
  artifact, even when its content digest later matches protected `main`.
- Do not run the GitHub Actions service or CI checkout as `maddy`.
- Do not give the builder account personal credentials, signing keys,
  publication credentials, deployment credentials, or unrelated private data.
- Do not split automated and manual CI-equivalent builds across different
  macOS users, Apple-container application roots, caches, or persistent
  workspace sets.
- Do not let debug and release share a configuration-specific output path or
  force either configuration to clean the other's valid state.
- Do not wipe downloads, SDKs, images, build workspaces, compiler caches, or the
  Apple-container application root during ordinary job setup or teardown.
- Do not combine the release signing subkey, GitHub release publication, GHCR
  publication, R2 metadata publication, R2 package-object publication, or
  Worker deployment credentials in one identity or job.
- Do not claim that a second macOS account or Apple container protects personal
  state from a same-host kernel, firmware, hypervisor, or privileged-service
  escape.
- Do not use a persistent Linux development machine as a runner or gateway.
- Do not add `collider ci`, `collider dev`, `collider remote`, a worker daemon,
  source-snapshot service, or remote-execution protocol.
- Do not make CI the owner of a generic remote artifact or cache backend.
  Immutable GitHub Releases store only final qualified native package objects
  and their release index at the publication boundary. The private action CAS,
  trust-separated mappings, and allowlisted GHCR inputs owned by the
  [Linux x86_64 development host
  plan](linux-x86-64-development-host-plan.md) are development build
  accelerators, not CI provenance, qualification, release objects, or
  publication state. Protected-main may populate its own mapping namespace but
  never consumes developer-authority mappings.
- Do not treat Intel translation, QEMU, or software rendering as native
  qualification.
