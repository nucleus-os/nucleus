# CI diagnostic artifacts

## Invariant

Every admitted verification attempt exports bounded diagnostic evidence to its
GitHub Actions run. Export does not invoke Collider, acquire its execution
lease, rebuild a tool, or require an interactive host login. A crash in Collider
must not prevent collection. The hosted runner is discarded after its job, so
the uploaded bundle is the run's whole evidence: a scrubbed diagnostic copy of
the job's run records, not a product artifact or qualification record.

## Selection and contents

An attempt captures its start time before host validation. The collector selects
run manifests by exact admitted source revision, protected-main authority,
protected-main producer trust domain, and start time within that attempt. A run still marked
running after a crash is included. Older attempts and local-development records
are excluded.

The bundle contains selected manifests, event streams, run logs, and stage logs.
Its index records the GitHub run and attempt, source revision, outcome, available
planning and input-hashing durations, file sizes, omissions, and truncations.
The index does not label deferred tasks as executed work.

For macOS crash reports created during the attempt, collection selects only
Collider and the declared Swift/compiler/linker process allowlist in the
hosted runner user's diagnostic directory. Both report creation and crash capture
time must match. Export retains fault details, stacks, and image information
needed for symbolication, while omitting unrelated device identifiers and
report metadata. No process-memory dumps are exported. Failure collection has
a bounded ten-second grace period for asynchronous macOS report generation.

System-wide diagnostic reports are eligible only when the process is Collider
and its PID matches a selected run, in addition to matching the attempt time.
Other users' reports are excluded. No privileged helper or permission change is
used to read a report; inaccessible reports remain explicit omissions.

## Privacy and resource boundaries

The collector never exports environment dumps, credential files, the runner
user's home tree, source trees, caches, binaries, container storage, or unrelated
system logs. Discovered file paths cannot traverse symlinks, including parent
directory symlinks, and only regular files are read. Credential patterns and
known secret environment values are scrubbed before output. Scrubbing is
defense in depth, not permission for producers to log secrets.

Each file is bounded to 8 MiB. Large text logs retain their tail and are marked
as truncated; oversized structured records are omitted rather than emitted as
invalid JSON. Payload is bounded to 128 MiB and 512 files.
The index records omissions. Artifact names contain both run
ID and attempt number, and GitHub retains them for fourteen days under the
repository's normal Actions artifact access controls.

## Failure behavior

Collection and upload run after success or failure, with best-effort collection
on cancellation. Collection is independently time-bounded and cannot overwrite
the verification result. Missing upload data is an explicit diagnostic failure.
A terminated runner, forced cancellation, or report generated after the grace
period can still prevent export; an absent report is never evidence that no
crash occurred. A hosted runner is discarded after its job, so the uploaded
bundle is the run's only record. Checkout failure precedes repository-owned diagnostic initialization
and is investigated from GitHub's own checkout logs.

Collector contract tests run in CI before invoking Collider. They exercise
attempt isolation, interrupted-run selection, crash-field projection,
credential scrubbing, symlink rejection, and bounded output.

The collector tests, failure-path collection, and artifact upload passed in
[run 34017830255](https://github.com/nucleus-os/nucleus/actions/runs/34017830255).
That run exported both provenance and interrupted verification records after
SIGBUS, but the account directory supplied no matching IPS. Run `34018055028`
confirmed that Swift refuses runtime backtrace-on-crash in this privileged
execution context. That ineffective setting was removed without weakening the
host boundary. Exact-PID system-report collection covers the alternate macOS
report location; absence of a report still requires host crash-reporting
diagnosis, not speculative fixes to the failing task.

[Run 34018214851](https://github.com/nucleus-os/nucleus/actions/runs/34018214851)
passed all six collector contract tests, collected the interrupted run, and
uploaded the bundle after the repeated SIGBUS. Its index reports that the
account diagnostic directory is unavailable; no matching system-wide report
was found. Export is verified, but no crash stack has been recovered. The
recorded planning duration was 10.45 seconds, including 6.51 seconds of input
hashing; the earlier approximately two-minute delay preceded that phase.

[Run 34041675293](https://github.com/nucleus-os/nucleus/actions/runs/34041675293)
replaced the crash with an explicit expanded-graph dependency-cycle diagnostic
after scheduler validation was added. The cycle tied an image's production to
the compilation of its own signing tool through an unrelated packaging owner.
This supplies actionable evidence without access to the host or a crash stack.
