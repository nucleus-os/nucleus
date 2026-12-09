# Collider planning latency plan

Status: superseded by the
[Collider Go rebuild plan](collider-go-rebuild-plan.md). No phase executes.

## Invariant

Collider stays a per-invocation process with no daemon. Every piece of state
that makes an invocation fast after the first is a persistent, per-account,
content-validated file that Collider may discard at any moment and rebuild with
identical results. Warm planning is therefore an on-disk property, survives
reboots, and is identical in local runs and protected-main runs. No accelerator
executes work, holds a lock across invocations, or crosses an identity
boundary.

## Phase 1 — Measure warm planning

Run records already report planning and input hashing time. The catalog and
planning stages gain spans for package-graph reuse, source-tree enumeration,
file hashing, task identity computation, and plan reduction, recorded in the run
manifest.

Gate: `collider runs show` reports each span for an unchanged repeat of
`collider test rn` and of `collider verify all --dry-run`, and the spans account
for the whole planning time within one second.

## Phase 2 — Persist the input index

A per-account input index records, for every source file Collider hashes, its
path, device, inode, size, modification time, and change time with the content
digest computed from them, in the manner of git's index. A file whose recorded
stat fields all match reuses its digest without being read; any mismatch, or a
modification time not older than the index write, rehashes it. The index is
written atomically after planning and is validated by the Collider build that
wrote it, so a different Collider build starts a new index. Source enumeration
reuses Git's tracked-file list for tracked trees.

Gate: an unchanged repeat of `collider test rn` reads no source file contents
during planning; editing one file rehashes exactly that file; deleting the
index changes no task identity; and the warm planning time recorded in Phase 1
falls to under five seconds for `collider test rn`.
