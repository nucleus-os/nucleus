# Compositor launch and release readiness

Status: deferred until a distribution candidate is available for product
evaluation. This plan governs public recommendations and announcements.
It contributes no dependencies to the engineering execution order.

## Invariant

Recommend only the experience demonstrated by the exact candidate on its
advertised configurations. If evidence is missing, narrow the public claim
or wait. Keep technical scope and sequencing under the owning engineering
plans. The [product strategy](nucleus-product-strategy.md) explains the
audience and the [brand architecture](nucleus-brand-architecture.md)
distinguishes proposed names from installed identifiers.

## Scope of a recommendation

Evaluate the compositor independently and the complete desktop separately.
For the compositor, verify installation without the first-party shell,
operation with a named compatible shell, ordinary client progress during
shell loss and the supported security and recovery path. For the complete
desktop, also require the installed default shell's workflows. Identify
the shell and session components providing each capability. Withhold a
claim when its provider is absent. Never waive lock or privacy requirements
for a supported configuration.

The [shell technology decision](../desktop/shell/nitroui-shell-plan.md) adds no launch
prerequisite. Requalify the integrated desktop if the shell changes.

## Release record

Maintain one record per candidate. Identify the artifacts, revision,
distribution, kernel, driver, GPU, outputs, session configuration, test
workloads and evidence owners. Record each result as passed, failed or
unverified. Link the evidence, known limitations and reproduction steps.
Carry results forward only when the relevant artifact, environment and
behavior remain equivalent. Recheck every impacted result after a change.

| Claim | Required evidence |
| --- | --- |
| Installable and recoverable | [Distribution qualification](../distribution/linux-package-distribution-and-update-plan.md) for the advertised package source, clean install, session selection, upgrade, failed update recovery, removal and return to a working session |
| Suitable for daily work | Representative real applications, input and text entry, clipboard, accessibility, calls, sharing, fullscreen, suspend and resume on the advertised configurations |
| Correct presentation | Physical display tests for advertised scaling, refresh, color, cursor and multi-output behavior, including hotplug and loss of an output |
| Reliable under load | [Desktop concurrency](../desktop/desktop-concurrency-plan.md) and [memory safety](../desktop/desktop-handoff-qualification.md) records, client failure, bounded recovery, resource retirement and session teardown |
| Preserves privacy | Lock and unlock, denied capture, permission revocation, stale completions, shell restart and review of diagnostic data |
| Responsive and efficient | Matched workloads from [render benchmarking](../graphics/render-benchmarking.md) with frame timing, interaction latency, sustained load and power evidence for each claim |
| Competitive advantage | [Comparison protocol](../desktop/desktop-competitive-benchmarking-plan.md) for each named configuration and workload, including regressions and uncertainty |

A ranking is optional. Omit unsupported comparisons. Distinguish application
compatibility from hardware support and physical evidence from fixture
coverage. Provide a public support matrix and plain-language limitations.

## Phase 1 — Prepare a technical preview

Define a narrow audience and tested configurations from the release record.
Use an approved public name. Provide a verified download route, installation
and recovery instructions, known issues, support boundaries, a private
security reporting channel and a public issue template. Ask for minimal
diagnostics and explain how to inspect and redact reports.

Gate on a fresh tester installing and leaving the session using only the
published instructions. Require demonstrated recovery and working privacy
controls. Withhold a candidate with known data loss, lock bypass, unauthorized
capture or an unrecoverable installation. Label experimental features and
untested configurations explicitly.

## Phase 2 — Evaluate everyday use

Collect voluntary reports from repeated sessions across the proposed
support matrix. Include people outside the development team. Reproduce
failures on the identified artifacts and attach them to the relevant
configuration. Distinguish unsupported combinations from regressions
inside the advertised scope. Route findings to the owning engineering
area for technical assessment.

Gate on a reviewed release record for the stable candidate. Require
passing evidence for every advertised daily workflow, recovery path and
privacy guarantee. Withhold stable recommendation for unresolved session
loss, data corruption, security failures or broken advertised workflows.
Publish lesser limitations with their impact and any verified workaround.

## Phase 3 — Announce and maintain the stable product

Verify the delivered artifacts match the reviewed candidate. Publish
the support matrix, release notes, installation and recovery guide,
comparison methods, support contacts and instructions for reporting
regressions. Demonstrate the desktop using the same supported build.
Offer a separate opt-in for future platform and engine announcements.

Gate on independent retrieval and verification of the public artifacts,
working support channels and a named maintainer able to withdraw a faulty
recommendation and communicate recovery instructions. Reassess affected
claims on regressions. Transfer the release record and recurring checks
to the distribution contract when this plan closes.
