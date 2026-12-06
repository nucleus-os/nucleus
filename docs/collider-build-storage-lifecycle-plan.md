# Collider build storage lifecycle plan

Status: active.

## Invariant

Collider's store holds a steady state determined by the current build graph.
Repeated sweeps with unchanged inputs leave its total size flat, and an input
change grows it only by the state the new graph needs until the superseded
state is collected. Nothing in the store depends on a person remembering to
clean it.

- **Workspaces track their live data.** Every persistent workspace is mounted
  with online discard by the container runtime, so blocks freed inside a
  workspace return to the host when they are freed. No build process holds a
  capability to do this and no maintenance operation is needed.
- **Build state is keyed by role.** A workspace holds one build tree per stable
  role (component, architecture, build system), which incremental builds
  update in place. A change to flags or inputs changes task identities, not
  the directory a build writes.
- **Images are retained by reference.** The store keeps the images the current
  graph references and the previous generation of each, classifies every base
  image a containerfile names, and collects everything else.
- **Collection is automatic.** Every green protected-main sweep ends by
  collecting reclaimable storage, so the builder's store stays at its steady
  state; `collider cache prune` remains for local use.

Container execution itself is unchanged: every Linux action runs offline in a
fresh container as `nucleus-builder`, and no persistent Linux machine or worker
daemon is introduced.

## Phase 1 — Measure container overhead and storage growth

Run records gain spans for container creation, image unpacking, mount setup,
process start, and teardown for every OCI task, beside its command time. A
sweep's manifest reports the total of each span. A maintenance report lists,
for each persistent workspace, its allocated size, its live data, and the build
trees inside it with the role or invocation each belongs to.

Gate: a protected-main sweep's manifest attributes its OCI task time to
container overhead and command time; the workspace report accounts for each
workspace's allocated size within one gigabyte; the findings for both are
recorded in this phase.

## Phase 2 — Mount workspaces with online discard

The container fork passes mount options for named volumes through to the
guest's block mounts, which `containerization`'s block mounts already accept,
and Collider mounts every persistent workspace with `discard`. `collider cache
reclaim` and the runtime's maintenance trim are deleted.

Gate: deleting a gigabyte of files inside a workspace from a build container
lowers the workspace image's allocated size on the host by at least that much
before the container exits; the protected-main sweep's time changes within the
noise recorded in Phase 1.

## Phase 3 — Key build trees by role

The Linux and Android SwiftPM invocations use one scratch directory per
architecture and build system, so successive configurations rebuild
incrementally in one tree. Any other workspace whose Phase 1 report shows
per-invocation build trees moves to the same rule. Prune removes build trees
that no current role names.

Gate: changing a Swift flag and changing it back leaves one scratch directory
in the SwiftPM workspace, and the second build reuses the first build's object
files.

## Phase 4 — Retain images by reference

`cache status` classifies the base image of every builder containerfile. Prune
keeps the images the current graph references and the previous generation of
each builder image, and removes every other image with its unpacked snapshot
and content blobs.

Gate: after a builder image changes twice, the store holds exactly the current
and previous generations of it, and `cache status` reports no unknown images.

## Phase 5 — Collect after every green sweep

The protected-main workflow ends a successful sweep with `collider cache prune`
under the same admission, after the result is recorded. A failed or cancelled
sweep collects nothing, so the state a failure needs for diagnosis remains.

Gate: across three consecutive green sweeps with unchanged inputs, the store's
total size varies by less than the largest single workspace's Phase 1 noise,
and after an input change it returns to a steady state at the next green sweep.
