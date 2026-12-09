# Collider UI plan

Status: deferred. Every CI job now runs on GitHub-hosted runners, where GitHub
Actions presents each remote run: a log group per task, failure annotations,
and the run summary. Collider's own progress and inspection commands serve
local runs. This plan remains valid future work but takes no place in the
execution sequence. Its phases name the Swift Collider's machine outputs; when
it resumes, they are restated against the Go Collider's `plan --json`,
`--results`, `runs`, and `logs`.

## Invariant

The `collider` CLI remains the complete build, automation, inspection, and
machine-output interface. The Collider UI is a first-party NucleusUI application
written against the retained Swift API, and it is a presentation client of that
interface: it launches Collider operations and Collider's JSON inspection
commands as child processes, decodes their machine output into its own types,
and renders it. The only store files it reads are log files, read-only, at
paths Collider's machine output names; everything else arrives as machine
output. It never imports Collider's packages, never executes actions, controls
locks, or schedules tasks, and
introduces no daemon and no independently versioned protocol: live updates come
from following the run's event log, and planning is Collider's own. Every machine
output it consumes is a general-purpose CLI output that remains useful to
scripts and agents without the UI. Its producer and consumer ship from one
build, so those outputs carry no version field.

The UI is an executable target of the root package in the top-level
`collider-ui/` directory, runs on the Nucleus macOS AppKit host, and is built
and launched with `collider run collider-ui`. Its log, graph, and terminal views are
NucleusUI views with no JavaScript layer.

Every performance gate in this plan measures the 99th percentile frame time
reported by NucleusUI's frame timing and requires it to stay within the display
refresh interval of the screen the window is on. Its terminal pane is the shared
Nucleus terminal component from the [Nucleus terminal plan](nucleus-terminal-plan.md).

## Phase 1 — Complete Collider's observation output

`collider runs watch --format json` already reports task starts, outcomes,
failure excerpts, and the run's result. It gains host phase starts and
finishes, operation starts and finishes with their invocation, resource waits,
and a progress record at a fixed interval carrying completed and total task
counts and the active tasks. Each record names its kind in `event`. The watch
follows the run's event log through kqueue on macOS and inotify on Linux
instead of polling it, so records reach a viewer as the run writes them. The attach
record names the run log's path, and every task record names the task log's
path, so a viewer opens logs without a further command.

Every recorded operation started with `--progress-format json` writes, as its
first machine record and before planning, a record naming its run ID and run
log path. A launcher learns which run it started from that record rather than
from the run list.

`collider graph --format json --run <id>` reports the plan that run executed:
every planned task with its readable label and its task ID, every dependency
edge from a consuming task to the task producing the artifact it consumes, and
each task's state as the run's events reduce it.

Run and task logs stay readable to the developer account that owns the
checkout, as they are today, because the viewer reads them directly.

Gate: registry-fixture tests cover every new record kind, the first record of a
launched operation, and graph state reduction. Watching a real local run
produces task counts equal to that run's terminal summary, and every log path
it names opens from the developer account.

## Phase 2 — Build the Collider client module

`ColliderClient`, a library target in `collider-ui/`, runs `collider` commands
through swift-subprocess, which the root package already depends on. The
application receives the checkout root when `collider run` launches it, and the
client runs the installed `collider` command with that root as its working
directory, because Collider refuses to run outside a clone. Each command runs
in its own process group with standard input from `/dev/null` and no
controlling terminal, in the invoking account. Standard output decodes line by line into
the client's own `Decodable` record types for the Phase 1 outputs and for
`collider runs list` and `runs show`, and each command is exposed as an
`AsyncSequence` of records ending in its exit status. Cancelling a sequence
delivers SIGINT to the command's process group, which Collider treats as
interruption, and the client terminates every group it still owns when the
application exits. The directory lands with its entry in the repository's
first-party package layout.

Gate: tests drive the client against recorded JSON fixtures and against a
`/bin/sh` stand-in for `collider`, covering record decoding, partial lines,
cancellation delivering SIGINT, exit status, and that client teardown leaves no
child process.

## Phase 3 — Build the application and run navigation

The `ColliderUI` executable opens a window on the macOS AppKit host. A run list
from `collider runs list` follows the active run through `collider runs watch`.
A run detail shows the task timeline from recorded starts and outcomes, the
critical path and scheduling wait from the run manifest, and the failure excerpt
of a failed task. The UI starts build, test, and verify operations as `collider`
child processes with `--progress-format json`, takes each operation's run from
its first record, and cancels operations through the client.

`collider run collider-ui` builds the app through an ordinary `collider build`
child, exactly as one typed by hand would, then launches it in the invoking login session, because an AppKit app needs that
session's window server.

Gate: an operation started from the UI is followed to completion and its run
detail matches `collider runs show`; a second operation cancelled from the UI
records as interrupted and leaves no child process behind.

## Phase 4 — Build the live log viewer

`LogView` is a NucleusUI view over one log file at a path Collider reported. It
reads the file by offset and maintains an incremental line index, so a log is
never held in memory whole; a live log is followed by reading past the last
indexed offset as the file grows. It lays out and draws only the visible lines
in one monospaced font without wrapping, with horizontal scrolling. An SGR
parser turns ANSI colour and style sequences into styled text runs; other
control sequences are stripped, because task logs are not terminal sessions.
Search scans the file on a background task in chunks and reports matches as it
finds them. The view jumps to the lines of a task's failure excerpt.

Gate: a stage log of at least 1 GiB opens, scrolls, follows, and searches within
the frame budget with bounded memory, and SGR rendering matches recorded
fixtures.

## Phase 5 — Build the task graph view

A layout module computes a layered layout of the graph Phase 1 reports for a
run, with tasks labelled by their readable labels and their task IDs shown in
detail:
longest-path layer assignment, barycentric crossing reduction, and coordinate
assignment, deterministic for one graph. `TaskGraphView` draws it through
`GraphicsContext` with pan and zoom, colours each task by its live state from
Phase 1, filters by component, and opens a task's detail and log on selection.

Gate: the complete `collider verify all` plan lays out deterministically and
renders within the frame budget while a run updates task states.

## Phase 6 — Add the terminal pane

This phase begins once the [Nucleus terminal plan](nucleus-terminal-plan.md) is
complete. The Collider UI gains a pane holding a `TerminalView` that runs the
user's shell in the checkout, beside the run and log views, so a command started
in the pane is followed in the run list like any other Collider run.

Gate: a `collider` command typed into the pane appears in the run list, and its
logs open in the log viewer while it runs.
