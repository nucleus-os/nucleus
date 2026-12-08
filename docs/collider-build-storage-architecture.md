# Collider Build Storage Architecture

## Invariant

CI keeps no store. Every hosted CI job starts from an empty runner and carries
warm state only as products fetched by task identity, under the
[hosted CI plan](hosted-ci-plan.md); every store this document describes is a
development store owned by one account on one machine.

Each role's host owns authoritative source, acquired inputs, credentials,
provenance, and finished artifacts. Build intermediates and compiler caches
live only in Collider-owned persistent workspaces, which are directories in
the account's store. Every path an action writes is a declared output,
workspace, or scratch effect.

Deleting every persistent workspace leaves the checkout capable of rebuilding
every product from its declared host inputs. A workspace is therefore
reconstructible state, never authoritative source, provenance, or a publication
boundary.

A bounded export hands a declared artifact from a build workspace to host-owned
artifact staging. Native package and repository assembly consume those staged
artifacts. The signed snapshot in the repository-metadata R2 bucket, the
Cloudflare Worker at `packages.nucleus-os.org`, and the immutable package-object
backend form the product publication boundary. GitHub Releases are the initial
package-object backend; a dedicated R2 bucket takes over at the hard cutover
defined by the Linux package distribution plan. Persistent workspaces and
Collider caches never form any part of that boundary.

## Host layout

Each account owns its store. On macOS the roots are
`~/Library/Application Support/Nucleus/Collider`,
`~/Library/Developer/Nucleus/Collider`, `~/Library/Caches/Nucleus/Collider`,
and `~/Library/Logs/Nucleus/Collider`. Launch agents belong to the invoking
user's login session. Editor SwiftPM scratch also stays in that user's
Developer directory. Collider uses the default macOS Data filesystem. On Linux
the roots are the account's XDG base directories.

No machine-wide store exists: each account owns its store, and CI's is the
job's own, warmed only from the product store.

## Declared Effects

An action reads and writes what it declares and nothing else. The action
filesystem enforces its declared effects for every file operation Collider
performs on the action's behalf, and the scheduler orders tasks by those
effects. Commands an action runs see the host at its real paths; on the Linux
role each runs in its own network namespace unless the action declares network
access, as the [Collider architecture](collider-architecture.md#network-boundary)
defines. Identity, not isolation, makes what an action may read a statement
about that action: every input it reads is a declared input of its task.

## Storage Classes

An action's effects fall into four disjoint classes:

- An input is source, a downloaded input, an SDK, a lock, or a credential the
  action reads.
- An output is a declared host-visible product of the action. Collider models
  it as an output effect, not as scratch state.
- A persistent workspace is a directory owned by one logical component,
  artifact target, and role. Materialized source, build trees, and compiler
  caches use separate workspaces.
- Scratch is state an action creates and removes within its own execution.

## Ownership and Lifecycle

Every host storage declaration names one owner, its producers, its storage
class, a root, a narrower deletion boundary, and one typed retention policy.
Source, identity, provenance, and publication state is `protected`.
Reconstructible host materializations use `singleWorkingSet`; their producer
replaces the current contents in place and component clean may remove the whole
set. SwiftPM scratch directories use `taskIdentityContexts`; the current
catalog supplies the retained `sha256-*` paths. Generation stores use
`keepActiveAndRollback`, compiler caches use an owner-enforced
`toolManagedLimit`, and run records use `boundedHistory`. A path that does not
match a declaration and policy is unknown, not implicitly disposable.
Diagnostic directories use the same bounded-history policy and retain their
newest declared number of immediate, non-symlink entries. Active service logs
declare the exact files the service owns. RunRegistry separately protects its
lock root and `latest` index while applying active-run-aware history retention.

Status classifies each observed object as `active`, `protected`, `retained`,
`reclaimable`, or `unknown`. Only `reclaimable` objects are deletion candidates.
Unknown objects remain visible and survive every clean and prune operation.

Catalog construction validates all writable action effects against these
declarations. One writable path must map to exactly one declaration owned by
the action's component or to an explicitly shared runtime-owned declaration.
Removable declarations require producer workflow locks, cannot overlap one
another, and cannot overlap authoritative source or identity storage.
An `unrestricted` effect is an explicit escape from Collider storage ownership
for an external installation or operating-system integration boundary. It is
still enforced by the action filesystem but is never reported or reclaimed as
Collider cache state.

Persistent workspace identity consists of its owner key, artifact target, and
role. A persistent workspace is a directory under the store's `workspaces`
root, one per identity; Collider reports and removes it through its storage
operations. A recipe declares capacity and retention and reaches the directory
through its declaration; it does not choose the backing path.

The component graph is the workspace lifecycle registry. A workspace used by
exactly one component belongs to that component; a workspace intentionally used
by multiple components, such as the root Linux SwiftPM build tree, belongs to
the catalog rather than to any one consumer. `collider clean <component>`
acquires the same workspace locks as build actions and removes only that
component's inactive exclusive volumes whose declarations permit explicit
cleaning, alongside its declared host clean roots. Durable source workspaces
are protected from both component cleaning and cache pruning.
`collider cache prune` removes only inactive Collider-owned volumes whose
identities no longer exist in the current component graph. Dry-run reports the
same targets without deleting them, and cache status classifies owned volumes
as active, retained, or reclaimable.

Retention runs in three layers. An inventory reads declared roots, active
generation links, workspace directories, and run records once. A pure planner
decides from that inventory alone what each policy retains and what it may
reclaim, with a reason for each object. A collector removes only what the plan
reclaims, and refuses any target that traverses upward, leaves its declared
root, is or passes through a symbolic link, or changed after the inventory saw
it; one refusal never stops the rest.

Collection follows every successful graph command under the same admission:
expired run records, history and generations beyond their counts, and
unreachable SwiftPM task-identity contexts beyond each declaration's retained
count. A failed command collects nothing. An explicit `cache prune` also takes
every unreachable context and every workspace directory no declaration claims;
it deletes no unknown path, and under host execution admission it reacquires
the affected workflow locks and plans again before collecting. A workspace
keeps one build tree per stable role, so flags change identities, not
directories.

Each generation declaration supplies the exact naming contract for its durable
generations and, separately, any interrupted candidates. Retention therefore
handles legacy content IDs, full artifact digests, and product-specific names
without a global filename assumption. Native package publication adds a
reachability pass after both architecture qualifications: it retains the active
and one rollback cohort per lane, derives the exact product/archive live set
from those manifests, and removes only known unreferenced store objects. The
reachability pass is always assessed because generic cache pruning can remove a
generation and thereby change the live product set without changing the package
task identity. The product-store root remains protected from generic clean and
cache-prune logic.

Default `collider cache status` reads only bounded metadata and shallow owned
roots, with persistent workspaces measured as directories in the store.
`--measure-allocations` is the explicit recursive measurement mode; nothing
records a measurement between runs. Prune
reports selected allocated bytes separately from post-operation physical space
recovered, because sparse files and hard links make those values semantically
different.

## Recipe Rules

A recipe reads source and acquired dependencies as declared inputs, performs
high-churn compilation in persistent workspaces, and copies only final products
into declared outputs. Architecture-specific work never shares an intermediate
workspace. Compiler caches are separate from build trees so their retention and
reset behavior remains explicit.

Build actions do not acquire dependencies or access external networks.
Acquisition tasks finish resolution and downloads before a build action
begins.
Run logs remain host-owned observations and are not build storage.

No recipe may retain a second host-backed intermediate path after it adopts a
persistent workspace. Socket and FIFO paths used by a running product are
runtime session state and do not become build intermediates.

## Reproducibility Boundary

Persistent workspaces may be reset or deleted at any time without losing an
authoritative input or output. A cold build after deleting all Collider-owned
volumes must reproduce the same declared artifacts. A warm build may reuse
workspace state, but task identity, host input fingerprints, and artifact
validation remain authoritative; volume contents never decide whether an action
is current.
