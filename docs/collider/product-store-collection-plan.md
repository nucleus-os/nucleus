# Product store collection

Status: deferred. The [inventory](collider-build-qualification.md#product-store-inventory)
read after the Linux environment's replacement found nothing eligible and
no charge to recover: no root expires before 2027-03-08, and the store is
a public package. Resume when a reading after that date shows material
bytes that only expired roots name, or when the registry's terms change.

## Invariant

Every supported release, platform pin and rollback cohort remains fetchable
and verifiable from an empty cache. Follow the [store's retention rules](collider-architecture.md#product-store).
An incomplete inventory, unresolved proof or concurrent publication takes
precedence over reclaiming space.

Protected main [records the durable roots](ci-architecture.md#release-qualification):
each qualification and promotion, and the publications and consumptions
older deliveries recorded. The
[inventory](collider-build-qualification.md#product-store-inventory)
measures growth. Keep those records even if collection remains deferred. Before resuming, record the measured cost,
expected recovery, operating budget and decision in build qualification.

## Phase 1 — Compute reachability without deleting

Read immutable manifest digests for all protected revisions in the last
90 days, the latest passing sweep, published releases and supported rollback
cohorts. Include reused products and dependencies shared across targets.
Follow each edge through layers, qualifications, reproduction results and
attestations, including legacy detached proofs. Preserve in-flight work
and enforce a minimum age covering publication and inventory delays.

Default to the existing store. Consider a separate permanent release store
only if measured costs or retention constraints justify the extra copy and
verification path. Before relying on a split, copy the full retained closure
and prove independent retrieval with the original source unavailable.

**Gate.** Exercise the registry fixtures with an old release, an independent
platform pin, a rollback cohort, a recent hit on an old dependency, a shared
layer, an orphan, a partial upload and an interrupted inventory. Identify
only unreachable, old enough objects. Missing history or a failed lookup
must prevent any deletion.

## Phase 2 — Prove recovery and audit the production dry run

Collect in an isolated registry. Interrupt and resume the collector,
race it against publication and introduce a new root after the scan.
Require a fresh reachability check before removal. Exercise failure of
the guard that protects concurrent publications. Stop on uncertainty.

Run the same selection against production with read-only access. Publish
the inventory cut, retained and candidate digests, reasons and unique
recoverable bytes. Reconcile the report with every release and rollback
record. Keep deletion credentials out of planning, builds and pull requests.

**Gate.** Fetch the retained fixtures from empty caches and verify bytes,
proofs and qualifications. The production report accounts for every root,
has no unexplained gaps and predicts a material saving.

## Phase 3 — Qualify bounded collection

Use an isolated maintenance identity and a bounded first batch. Recheck
the inventory, publication guard and eligibility immediately before each
removal. Record each decision, halt on disagreement and verify recovery
before expanding the scheduled work.

**Gate.** After the first production collection, run the reproduction sweep
and [fresh release fetches](collider-build-qualification.md#fresh-release-fetch).
Verify the latest unified SDK, an older platform pin and a rollback cohort.
Compare actual bytes reclaimed with the dry run. Preserve the procedure
and results in [build qualification](collider-build-qualification.md),
update [store ownership](collider-architecture.md#product-store) and retire
this plan.
