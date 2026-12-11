# Sanitizer lanes plan

Status: complete. Its rules live in the
[CI architecture](ci-architecture.md#sanitizer-lanes) and, for locks, the
[runtime architecture](nucleus-runtime-architecture.md#locks).

## Invariant

The address, undefined-behavior, and thread sanitizer lanes build and run on
the Linux x86_64 role with the same toolchain as every other Linux lane, and
protected main runs them. A sanitized binary links against the sanitizer
runtimes of the exact compiler that instrumented it: the runtimes the Linux
role's runner toolchain installs, never runtimes copied from another
toolchain.

## Phase 1 — Use the runner toolchain's sanitizer runtimes

Achieved: Collider builds every sanitizer lane natively on the Linux
role with the pinned swift.org toolchain, with no target Swift SDK.

The sanitizer selections compile with the Linux role's host Swift toolchain,
whose Clang resource directory carries the compiler-rt sanitizer runtimes
(`libclang_rt.asan`, `ubsan_standalone`, `tsan`, with their `.syms` and
preinit objects) of that exact compiler. Each lane's key names that
toolchain's declared version, so a toolchain update re-executes every
sanitizer lane.

Gate: on the Linux role, a sanitized test product for each sanitizer compiles,
links, and reports a deliberate fault.

## Phase 2 — Run every sanitizer selection clean

Achieved: every `sanitize.address.*`, `sanitize.undefined.*`, and
`sanitize.thread.*` task runs to completion with no report. Locks are
`NucleusSynchronization.Lock`, which ThreadSanitizer observes on Linux, because
Swift's `Synchronization.Mutex` takes contended locks in the uninstrumented
standard library there; the last two `Mutex` values, in `nucleus msg
record`'s event log, became `Lock`s when the plan closed. Fabric's
text-measurement tests, which once motivated a text harness, left with React
Native.

Gate evidence: all three selections pass on the Linux role.

## Phase 3 — Run sanitizers on protected main

Achieved: the sanitizer lanes are ordinary keyed tasks of three hosted
jobs, `linux-x86_64-sanitize-address`, `-undefined`, and `-thread`, one per
sanitizer configuration: a lane re-executes when a source it compiles changes
and is otherwise fetched as a pass record from the product store. Each
sanitizer is a configuration of its own, linking only frameworks built with
that sanitizer, so it leaves the other lanes' products untouched.

Gate evidence: every protected-main sweep from 28379ca7 through c85f2d20 that
ran to completion passed all three jobs. They run beside
`linux-x86_64-tests` and finish before it (on c85f2d20, 6 to 7 minutes
against its 9), so they add no time to a sweep.
