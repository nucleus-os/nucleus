# Desktop reporting plan

Status: deferred until Linux distribution resumes. Phase 1 needs no
distribution and can start alone. Phases 2 through 4 need published packages.

## Invariant

Nothing about a user's machine leaves it without that user's agreement.
Distributed and self-built desktops follow the same rules, and declining
costs no feature.

- **Off until answered.** No report is sent before the user answers. An
  unanswered, dismissed or unreadable setting means no.
- **Separate choices.** Crash reports and performance summaries each have
  their own setting. Agreeing to one never enables the other.
- **Inspectable.** The user can read the exact bytes of a report before
  sending it, and of every report already sent.
- **Allowlisted.** A report is a typed value whose every field this plan
  names. Free text, log lines and arbitrary key-value pairs have no field.
- **No identity.** A report carries no user, machine, installation or
  session identifier, and nothing that links two reports.
- **One process opens the network.** Only the reporter sends reports. The
  compositor, the session process and the shell contain no report upload code.
- **Removable.** The reporter is its own package. The desktop works without
  it, and a distribution can omit it without a patch.

Never collect window titles, application names or identifiers, file paths,
the command line, environment variables, input, clipboard or screen
contents, display serial numbers, network names, host names, locale or
location.

## What each channel answers

| Question | Channel | Agreement |
| --- | --- | --- |
| What fails, and on which hardware? | [Crash reports](#phase-1--capture-crashes-locally) | Asked for each report, or always when the user chooses that |
| How does the desktop perform on real hardware? | [Performance summaries](#phase-3--performance-summaries) | Off until enabled |
| Roughly how many systems use it? | [Repository counts](#phase-4--usage-counts) | None sent by Bitmeadow code; documented, and disabled in the package manager |

Summaries come from people who chose to send them, so they never describe
all users. Use them to find a combination worth reproducing. They support
no performance claim: background load, clock policy and workload are
unknown. Claims still need
[render benchmarking](../graphics/render-benchmarking.md) on a physical display.

## Ownership

`desktop/reporting/` owns the report types, the local store and the
reporter. The reporter earns a process boundary under the
[session process rule](../architecture/bitmeadow-runtime-architecture.md#session-processes):
it holds a privilege no other desktop process needs, runs briefly, and can be
absent.

- The compositor counts and hands typed totals to the session process over
  their existing channel. It never formats, stores or sends a report.
- The session process knows how each child ended. It writes the local
  record and starts the reporter in its own cgroup leaf when one is due.
- The reporter reads the local store and the user's choice, sends, records
  what it sent and exits. It holds no Wayland connection, control capability
  or configuration descriptor. Its failure never affects the session.
- The [configuration service](compositor/compositor-configuration-system.md)
  owns the choices as `reporting.crashes` (`ask`, `always` or `never`) and
  `reporting.performance` (`true` or `false`). The defaults are `ask` and
  `false`. A system policy file can force either off and can never turn one on.

`shell.offline_mode` stops the reporter too, as the
[offline rules](shell/shell-configuration-and-control-plan.md#phase-4--shell-schema-and-offline-mode)
require of helper processes.

The store is private to the user, below the session's state root. It is
bounded in count, bytes and age, and drops the oldest record first.

## Phase 1 — Capture crashes locally

Record each abnormal end of the compositor or shell. Send nothing.

A crash record holds:

- the role, build identifier, package version and distribution release;
- the signal or typed exit reason, including a stalled renderer or display
  thread and a device lost for good;
- for each thread, frames as a module build identifier and an offset, with
  no register, argument or stack contents;
- the hardware fields [performance summaries](#hardware-fields) use;
- the last entries of a fixed-size ring of enumerated events, such as a
  mode set, hotplug, device replacement, lock or shell relaunch, each with
  a coarse time before the failure and no associated value.

A stall or lost device can end the process without a signal, so the session
process creates a record from the exit reason alone when no trace exists.

Choose the trace source by experiment. Compare Swift's out-of-process
backtracer with reading the core that `systemd-coredump` kept. The first
does not depend on the host's core handler, which differs between
distributions. Judge each on traces through Swift, C++ and driver frames, a
corrupted stack, a stripped release build, and the time it holds the display
before relaunch. Bound that time: a trace that is not finished is abandoned.
A crash handler never allocates in, or waits on, the failed process.

Never upload or copy a core. Compositor memory can hold window contents,
clipboard data and typed text. `BitmeadowShellPamHelper` produces no record,
because its memory holds passwords, and neither do applications.

Add `nucomp report list`, `show` and `delete`. `show` prints the exact bytes
Phase 2 would send.

**Gate.** Kill, abort and corrupt each role in a test session, force a stall
and an unrecoverable device loss, and check one correct record each. Plant
marker strings in window titles, the clipboard, typed text, the environment
and a home path, and find none in any record. Relaunch stays inside its
bound with the tracer hung or missing. A crash loop stays within the store's
limits. The PAM helper leaves no record.

## Phase 2 — Send a reviewed crash report

After recovery the shell posts one notification offering to review the
report. It appears only once the session is unlocked, and a crash loop
produces one offer. Review shows the report as it will be sent, with Send,
Always send and Don't send at equal prominence. Dismissing sends nothing.
`nucomp report send` does the same without the shell, so a session with
another shell or a shell that cannot start can still report.

The reporter sends one HTTPS request to a dedicated origin, separate from
the [package repository](../distribution/linux-package-distribution-and-update-plan.md#repository-contract)
in host, storage and credentials. It retries a bounded number of times and
follows no instruction from the response.

The endpoint and the desktop are deployed independently, so reports carry a
schema version. The endpoint accepts only known fields and sizes. It
discards the client address after rate limiting, keeps it out of logs and
stores no request metadata. Delete individual crash reports after 90 days;
keep the grouped signature and its counts.

Package production keeps separate debug files for every published build,
keyed by build identifier, for as long as that version is offered.
Symbolication runs on the receiving side against those files.

Before the endpoint accepts a public report, publish a privacy notice naming
the operator, fields, purpose, retention and contact, and have the
consent flow reviewed against the law of the regions served.

**Gate.** A packet capture of a session shows no reporter traffic before
agreement, after refusal, in offline mode, or under a policy that forbids
it. The sent bytes equal the reviewed bytes. A crash in a published package
resolves to file and line. An unreachable, slow or hostile endpoint affects
nothing but the reporter. Removing the reporter package leaves a working
desktop that offers no report.

## Phase 3 — Performance summaries

Send at most one summary a week, covering the days since the last. Only
aggregates exist: no per-frame times, traces or event times are stored or
sent.

### Hardware fields

- GPU vendor and device identifiers, driver and driver version, for each GPU
  and whether it renders, scans out or both;
- CPU model and memory rounded to a coarse size;
- kernel release, reduced to its version numbers;
- for each output: resolution, refresh rate, scale, bit depth, HDR and
  variable refresh state. Never the make, model or serial.

### Performance fields

For each output, split by whether frames were composited or scanned out
directly:

- frames presented and deadlines missed, from the counters
  `nucomp msg` already reports;
- log-scale histograms of CPU and GPU frame time and of input-to-present
  latency;
- pipelines compiled while a frame waited, device replacements and
  abnormal exits.

Round counts to coarse buckets. Drop an output with too few frames to
summarize.

Counting stays on in every build because its cost is a few additions on
paths that already run. It adds no wakeup, timer, allocation, GPU query or
lock to a frame. Collect GPU time only where the renderer already measures
it. Totals reach the session process on an existing wake. The reporter runs
at session start or alongside other work, after a random delay, and never
wakes an idle desktop.

Ask once in the [first-run flow](shell/shell-settings-application-plan.md#phase-5--first-run-and-support),
with both answers at equal prominence and a link to a sample summary. Until
that flow ships, `reporting.performance` is the only way to enable it.

Combine summaries into weekly aggregates on receipt and delete each summary
within 30 days. Publish the aggregates and the schema. Withhold any group of
fewer than 20 summaries, because a rare combination of hardware can identify
its owner.

**Gate.** The summary matches `nucomp msg` over a scripted session. An idle
desktop has the same wakeups with counting present. On a physical display,
frame time with counting shows no measurable regression under the
[benchmarking procedure](../graphics/render-benchmarking.md). Two summaries
from one machine share no value beyond the fields listed here. Disabling the
setting deletes unsent totals.

## Phase 4 — Usage counts

Estimate use from requests package managers already make. Add no client
code, background client or package script: the
[distribution invariant](../distribution/linux-package-distribution-and-update-plan.md#invariant)
forbids one.

- **DNF.** Set `countme=1` in the repository file. DNF then adds a coarse
  age bucket to one metadata request a week, with no identifier.
- **APT and pacman.** Neither has an equivalent. Count metadata requests per
  day in aggregate, and never derive a per-client identifier from an address
  or user agent to improve the number.

The repository Worker increments counters by day, package family, version
and DNF bucket. It stores no address, user agent or individual request.

Report the DNF figure as approximate weekly systems and the others as
request volume. Never add them together or present either as users. Both miss
source builds and distribution repackaging, include automated installs, and
count systems that never start the session. Weekly performance summaries
give a separate lower bound on active desktops.

Document the counting on the enrollment page, with how to disable `countme`.

**Gate.** Synthetic requests from each package family produce the expected
counters and leave no per-request record in the Worker, its logs or storage.
With `countme` off, a DNF client is never counted as a system.

## Closing the plan

Move the invariant, field lists and retention rules into a reporting contract
under `docs/desktop/`, and add the reporter to the
[session processes](../architecture/bitmeadow-runtime-architecture.md#session-processes).
Adding a field afterward changes that contract and the privacy notice in the
same change, and asks again anyone who had agreed to the shorter list.
