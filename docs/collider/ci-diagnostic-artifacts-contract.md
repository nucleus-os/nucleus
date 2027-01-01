# CI diagnostic artifacts

## Invariant

Every build job uploads its Collider run records to its GitHub Actions run,
whatever its outcome, cancellation included. A hosted runner is discarded
after its job, so those records and the job's own log are the run's whole
evidence. A record explains the run without the machine that wrote it: what
each task's key was made of, how each task was satisfied, and where the time
went. Diagnostics never enter a product's identity: no key hashes a
duration, a job name, or a trace.

## Contents

The job's `.bitmeadow/runs` directory uploads as `collider-runs-<job>`, where
`<job>` is the name `collider ci jobs` gave it, and GitHub keeps it for
fourteen days under the repository's Actions access controls. Every
command that resolves tasks writes one run record, including one that
reuses everything. A checkout keeps its twenty newest records and its
newest failed or interrupted one.

Each run record holds:

- `plan.json` maps executed tasks to their `task-*.log` files in the
  same directory.
- `trace.jsonl`: the run's events, one JSON object per line, appended as
  they happen.
- `results.jsonl.gz`: each task's result as it settled, with its key and
  the canonical inputs the key hashes.
- `summary.json`: the run's state and every task's outcome, written when
  the run concludes.

A run that was killed has no summary and no `finish` event, and
`collider runs` reports it interrupted. Everything it wrote before stays
readable: a final line cut short is dropped, and every whole event and
result before it counts.

### Trace

The first event describes the run: its ID, its start by the wall clock, its
host role, the source revision (`+changes` when the checkout differs from
it), the Actions run and attempt, the job name from `COLLIDER_JOB`, and
the modes the command ran in. It also holds what tells two executions of
one key apart and enters no key: the processor count, the machine's system
and kernel release, a hosted runner's image and its version, and the test
seed the run gave its lanes. Every later event carries `at`, nanoseconds
since that start on the monotonic clock, so durations never follow a
wall-clock adjustment.

Work is recorded as spans, each a `begin` and an `end` event naming its
task. An `end` repeats its span's start, so a span is whole in one line. A
task's spans are:

| Span | Work |
| --- | --- |
| `prerequisites` | waiting for usable inputs |
| `identity` | deriving its key from its inputs |
| `host` | comparing this host's toolchains with the declared ones |
| `lookup.remote` | resolving the key on the product store |
| `verify` | verifying the product's proof and reading its metadata |
| `await` | waiting for another job to publish or hand off the product |
| `lookup.local` | reading this account's local result |
| `hold` | waiting for the checkout or a machine resource |
| `execute` | running the recipe |
| `slot` | an action waiting for a free execution slot |
| `action` | one action, with its class, outcome, and processor time |
| `transfer` | downloading a consumed output, with bytes and retries |
| `extract` | extracting a consumed tree |
| `confirm` | waiting, before keeping anything, for the tasks whose early outputs it started on to end |
| `store` | storing the outputs in the account cache, with bytes |
| `upload` | staging output blobs and configuration by digest |
| `commit.wait` | waiting for prerequisites to settle before final publication or acceptance of a hit |
| `publish`, `sign` | resolving the tag, publishing the manifest, proving it and setting the tag, with signing nested inside publication |
| `share` | handing the product to the run's other jobs |

An action's class is `compile`, `link`, `package`, `test`, `generate`,
`acquire`, or `other`. Retries are counted by class: throttled,
transient, and restarted. An `execute` span records how many tasks were
executing when it began.

On `lookup.remote`, `verify`, `await`, `transfer`, `upload` and
`publish`, `requests` counts paced registry attempts,
including retries. `dispatchWait` sums nanoseconds waiting for those
starts. `transport` sums nanoseconds from dispatch to response headers
or an error, excluding response body reads. These costs can overlap.
The report totals them by span as `requests`, `dispatchWaitSeconds` and
`transportSeconds`. Charge each shared blob check and transfer to
the originating upload. Count each task's tag check and write on
`publish`. Its byte count describes logical product size including
reused blobs. Signing includes batching and local proof verification.

A `diagnostic` event marks the first recognized error received per action.
A `test` event identifies a Swift Testing function start or end, argument
set start or repetition as reported by the runner. The `test` field holds
the redacted identity. Runner start and end bound startup and shutdown
inside unattributed time. Count device selection and pipeline warm-up
messages separately. Report receipt intervals with one function open,
multiple functions open and no attribution separately per executable.
Open functions at interruption have no inferred end. These intervals include
waits and exclude no runner overhead. They cannot establish individual
argument durations, actor occupancy or GPU latency. Earlier records without
events leave the whole executable unattributed.

A `ready` event releases verified inputs to local consumers in a
publishing job. The producer can still fail before it settles.
A `task` event settles a task: its key, role, configuration, state, the
tasks it needed, each producer output its inputs read with that output's
digest, and, for a task that reused nothing, the cause. The causes are
`absent` (no result exists for the key), `changed` (the checkout last
accepted the task under another key), `evicted` (this account held the
result and the cache reclaimed it), `untrusted` (the store names a product
without a valid proof), `unavailable` (the store could not be asked), and
`reproducing`. A cancelled task is `cancelled`, never `failed`.

A `pressure` event samples the machine every thirty seconds: load,
available memory, the kernel's processor, memory, and I/O stall shares, and
free space under the checkout and the account cache. The `finish` event
closes the trace with the run's state.

### Reports

The report of one attempt follows. The [lane comparison](#lane-comparison)
reads several attempts and leaves this report unchanged.

Pass an explicit GitHub Actions run URL to read one hosted attempt.
Append `/attempts/N` to select an earlier attempt. Otherwise Collider
pins the latest attempt before fetching jobs. For example, run

```sh
collider report --jobs 'linux-*' https://github.com/bitmeadowhq/bitmeadow/actions/runs/49617139814
```

The [Actions reader](../../collider/internal/actionstrace/actions.go)
uses the URL's repository, including a fork. It reads job status and
timestamps independently of the workflow name or runner labels. Report
positive creation-to-start intervals separately from job duration. They
include provider scheduling and do not identify a capacity fault. The
optional pattern selects job names and corresponding artifact suffixes.
The JSON report adds `github` with workflow and job data. Jobs without
uploaded traces still appear there. With no matching traces the report
contains only GitHub data. Never infer success or zero work from a
missing trace. Reruns exclude records from other attempts even when
GitHub lists them together.

Read only regular trace entries in memory, with a 64 MiB limit per
archive and 128 MiB of expanded traces per report. Check the archive
digest when available. No artifact can populate a build cache, grant
publication authority or certify a revision. Local IDs and directories
work offline without GitHub access or a particular CI provider.

`collider report RUN...` reads traces. For one run it reports wall time,
each kind of work, actions by class, executed time divided into reusable,
duplicate, failed, cancelled, and abandoned, and the critical path: the
chain of waits and work that decided when the last task settled. Spans a
killed run never ended are reported as unknown past the trace's last
event, with the share of the run's span time that is known.

For each finished run with complete spans and at least one action,
`runs[].afterActions` reports elapsed seconds from the last action's end
to run completion and the count of publication spans ending in that
interval. Include publications that began earlier. Other work can also
occupy this interval. Inspect the critical path to attribute the delay.

Follow the last input to release the consumer. Use `ready` for local
work when present and settlement for another job's inputs. When a
prerequisite settles during `commit.wait`, follow that prerequisite
through publication and omit the consumer work that overlapped it. Do the
same for one that ends during `confirm`. A consumer's `early` lists the
needs it started on early: each released it at its `offer` event.
Charge completed recipes blocked by a failed publication to failed work.
Count execution without a final result in a killed run as abandoned.

Given the records of several jobs it joins them by the keys they
exchanged. A job that awaited a product continues its critical path in the
job that executed that key, with the handoff delay between them. Each
job's offsets are placed by its own start; a consumer that received a
product before its producer's clock says it existed bounds the two clocks'
disagreement, which the report states instead of a negative delay. A key
two jobs both executed is duplicate work. Runner time is the sum of the
jobs' wall times.

For a [registry scheduling comparison](collider-build-qualification.md#hosted-publication-burst)
use the complete set of handoffs, including those off the critical path.
Within one workflow attempt join each consumer's verified `hit` and
completed `await` to its unique successful producer's `publish` by full
key. Place both ends on the timeline above. Measure from the end of
publication to the end of the wait. Count waits starting after publication,
ambiguous producers, missing spans and clock inversions separately.
Never infer a zero delay for missing evidence. The JSON report's
`exchanges.samples` lists matched delays in ascending order. Its
`queueSeconds`, `transportSeconds` and `requests` cover the entire
consumer wait (`waitSeconds`), including work before publication.
Late starts remain in the distribution. Missing or ambiguous producers
and inverted timestamps only contribute to their respective counts.

Across attempts compare both the full populations and their common
producer task and consuming job pairs. Keep the request budget fixed.
Report the population size and median. For at least twenty observations
also report the sample at zero-based index `floor(0.95 × (n − 1))` in
ascending order for continuity with the hosted series. Keep summed
publication, slot waits, retries and runner occupancy separate from
elapsed time. Compare the sum of `upload` and `publish` with older
`publish` spans. Report `commit.wait` separately and count signing only
once.

`collider explain` compares two resolutions: this checkout's last accepted
identities under `.bitmeadow/identity`, a plan, a run record, or a
`--results` file. For each changed key it names the changed sources, recipe
files, arguments, and tools, and follows each changed consumed output into
its producer until it reaches the inputs that changed first. Two
resolutions of one key that retrieved differently are reported with both
outcomes. Both commands print JSON with `--json`.

Crashes are recorded in the logs that already exist:

- a Collider crash prints every goroutine's stack to the job log;
- a compiler crash prints its stack dump into the task's log;
- a Linux test lane names the Swift backtracer, so a crashing test prints the
  crashed thread's backtrace into its log.

The job summary lists each failure with the end of its log, and compiler
errors become annotations on the changed files.

### Lane comparison

A failure and a pass of one lane under one key are two observations of
that lane. `collider report --lanes RUN...` shows each lane whose tests
failed beside every other execution of it under the same full key, on the
same role and in the same trust domain. Those executions read the same
sources, products and test selection, so differing outcomes are evidence
about the lane or the machine and never about a change. A match warrants
investigation and establishes no cause. The comparison reads records: it
retries no lane, qualifies no product, enters no key, and exits zero
whatever it finds.

A lane is a task whose record holds a `test` action. An observation is a
record in which the lane's test actions ran to their end:

- a pass, when the task settled `executed` or `reproduced` and every test
  action succeeded;
- a failure, when a test action's program reported one. Its kind is read
  from what the action recorded: `assertion` for a nonzero exit, `crash`
  for a signal, which a sandbox reports as exit status 128 plus the
  signal's number, and `timeout` for the lane's silence bound.

Each observation keeps its own outcome, revision, run record, hosted
attempt and job, the address of each test action's log, and its
conditions: host role, modes, processor count, system, kernel, runner
image, test seed, whether the host's own toolchains keyed it, the tasks
executing when it began and the last pressure sample before its tests.
The report names each condition the observations do not share. Their
order decides nothing: a failure before a pass, as in a rerun, and a
failure after one, as in a sweep that repeats a stored pass, are both
reported, earliest first.

Everything else the records hold of the lane is listed as no observation,
with the reason:

| Reason | The record |
| --- | --- |
| `reused` | took the result as a hit, from the cache or from another job |
| `cancelled` | was interrupted while the lane ran |
| `blocked` | never ran the lane, because a prerequisite failed |
| `runner` | failed before a test program reported |
| `transfer` | failed to receive an input |
| `publication` | failed after the tests passed |
| `incomplete` | ends before the lane settled, or holds no ended test action |
| `another key`, `another role`, `another trust domain` | settled the lane under what makes it another lane to compare |

An edited source, another test filter, repetition count or trace directory
each change the key, because the test selection enters it. A settlement
under another key is `another key` however it settled there. The text and
the summary print several exclusions that share a reason as their number
and the latest of them; the JSON keeps each.

A RUN selects records and fixes their trust domain. A record never names
its own.

- A run ID, a run directory or a directory of run directories is read from
  disk, and by default every run the checkout retains. These records form
  the domain `local records`: whoever names a directory vouches for it.
- A GitHub Actions run URL selects every attempt of that run, or the one
  `/attempts/N` names. Any number may be given.
- One `https://github.com/OWNER/REPO/tree/BRANCH` selects the branch's
  retained history: its runs created within `--since`, by default the
  fourteen days records are kept, newest first. A run that passed in its
  only attempt holds no failed lane and is counted without being opened. A
  lane that fails fails its job, so of a run with a failed job the reading
  takes the records of the jobs that failed, from every attempt. It asks
  GitHub about eight runs at once, because GitHub takes a second or more
  to list one run's jobs. The reading opens no further run once it has
  made `--requests` GitHub requests, 600 by default. The branch's runs
  stop at five sixths of them and the older runs left unread are counted.
  The rest are kept for the runs the product store names.

A hosted record's domain comes from GitHub's description of its run:
`OWNER/REPO@BRANCH` for a run of the repository's own branch, and
`pull request HEAD:BRANCH` for a pull request event or a head in another
repository, whatever the branch is called. A record is accepted only from
the artifact named for its job, for the run and attempt its header names.
Its job ID and address come from the one job of that attempt with its
name. Two jobs of one attempt that share a name are given neither, and
their records stay separate observations.

A lane that passed in a job that never failed, or in a run that passed, is
in none of those records. For each key that failed on a branch with no pass
among them, the comparison asks the product store which run attempt built
the product under that key, which is the invocation its verified provenance
names, and reads that run's records, those of every job. The answer selects
records and stands for no pass: only a record of the tests is an
observation. The report says what the store answered, and names a run it
had no requests left to read. An archive is asked for once in a reading.

Evidence that cannot be read is listed as unavailable and never counts as
a pass: an expired artifact, an archive over the size limit or unlike its
digest, a record filed under another job, a failed job whose listed
records hold none of its attempt, as an archive written before the
record's current form does, and a failed job with no record when its name
leaves records elsewhere in the reading. A job that records nothing by
design holds no lane. A log the record no longer holds reads as not
retained, and the observation stays what its trace says.

The hosted reading holds each archive to 64 MiB, one run's expanded traces
to 128 MiB and a record's plan to 8 MiB. It reduces each record to what it
settled before reading the next few archives, and never copies a log: the
report gives each log's artifact and path, and the log stays with its run.

`--json` prints `records`, `matches`, `unmatched` and, for hosted readings,
`hosted` with the attempts read, the unavailable evidence and the branch
window. The text prints what was read, the lanes, and the unavailable
evidence last. In a hosted job the comparison is also appended to the
job's summary in the same order, where lanes that failed and passed come
first. GitHub drops a step's summary over a mebibyte, so lanes past
768 KiB and unavailable evidence past 200 pieces are counted and left to
the JSON.

The [sweep](ci-architecture.md#diagnostics) runs the branch comparison
after its reproduction jobs and keeps the JSON as `lane-comparison` for
ninety days.

## Boundaries

Build credentials reach Collider only through its environment. An explicit
Actions report or lane comparison uses `GH_TOKEN`, then `GITHUB_TOKEN`,
then an existing `gh` login for github.com when available. Otherwise it
attempts anonymous reads. Artifact downloads may require Actions read
access. Send the token only to the GitHub API and remove it on redirects.
The lane comparison reads the product store without a credential. Never
write credentials into command arguments or logs. Free-form text in a
trace or a result, such as an error, passes through the report's
redaction first: registered secrets are
removed, the checkout's path becomes `.`, and the user's home becomes `~`,
so a record names no host-specific path. Task logs are the tools' own
output and are not rewritten. A runner that is terminated before the upload
step runs leaves only GitHub's own job log; the absence of a record is
never evidence that a task passed.

Recording costs about two microseconds a span and a few dozen spans a
task, which is below the resolution of any figure a report prints.
