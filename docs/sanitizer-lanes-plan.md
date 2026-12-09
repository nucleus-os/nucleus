# Sanitizer lanes plan

Status: active. Phase 1 is complete in the Go Collider. Phases 2 and 3 gate
on `sanitize-linux`, the protected-main job that runs every `sanitize.*`
task.

## Invariant

The address, undefined-behavior, and thread sanitizer lanes build and run on
the Linux x86_64 role with the same toolchain as every other Linux lane, and
protected main runs them. A sanitized binary links against the sanitizer
runtimes of the exact compiler that instrumented it: the runtimes the Linux
role's runner toolchain installs, never runtimes copied from another
toolchain.

## Phase 1 — Use the runner toolchain's sanitizer runtimes

Achieved: the Go Collider builds every sanitizer lane natively on the Linux
role with the pinned swift.org toolchain, with no target Swift SDK.

The sanitizer selections compile with the Linux role's host Swift toolchain,
whose Clang resource directory carries the compiler-rt sanitizer runtimes
(`libclang_rt.asan`, `ubsan_standalone`, `tsan`, with their `.syms` and
preinit objects) of that exact compiler. The host-environment record already
names that toolchain's version, so a toolchain update re-executes every
sanitizer lane.

Gate: on the Linux role, a sanitized test product for each sanitizer compiles,
links, and reports a deliberate fault.

## Phase 2 — Run every sanitizer selection clean

Every `sanitize.address.*`, `sanitize.undefined.*`, and `sanitize.thread.*`
task runs to completion, and every report the lanes produce is fixed at its
cause. Locks are `NucleusSynchronization.Lock`, which ThreadSanitizer
observes on Linux, because Swift's `Synchronization.Mutex` takes contended
locks in the uninstrumented standard library there. The thread lane gains
a harness for NucleusUI's text measurement, since a release build compiled per
file once crashed Fabric's text-measurement tests, which leave with React
Native.

Gate: all three selections pass on the Linux role.

## Phase 3 — Run sanitizers on protected main

The sanitizer lanes are ordinary keyed tasks of the `sanitize-linux` job: a
lane re-executes when a source it compiles changes and is otherwise fetched
as a pass record from the product store. Each sanitizer builds in its own
SwiftPM build directory, so it leaves the other lanes' build state
untouched.

Gate: two consecutive protected-main sweeps pass with the sanitizer lanes
included, and their results record the time the lanes add to a sweep.
