# Sanitizer lanes plan

Status: active.

## Invariant

The address, undefined-behavior, and thread sanitizer lanes build and run on
the Linux x86_64 role with the same toolchain as every other Linux lane, and
protected main runs them. A sanitized binary links against the sanitizer
runtimes of the exact compiler that instrumented it: the runtimes the Linux
role's runner toolchain installs, never runtimes copied from another
toolchain.

## Phase 1 — Use the runner toolchain's sanitizer runtimes

Status: deferred until Phase 6 of the [hosted CI plan](hosted-ci-plan.md)
deletes the target Swift SDK.

The sanitizer selections compile with the Linux role's host Swift toolchain,
whose Clang resource directory carries the compiler-rt sanitizer runtimes
(`libclang_rt.asan`, `ubsan_standalone`, `tsan`, with their `.syms` and
preinit objects) of that exact compiler. The host-environment record already
names that toolchain's version, so a toolchain update re-executes every
sanitizer lane.

Gate: on the Linux role, a sanitized test product for each sanitizer compiles,
links, and reports a deliberate fault.

## Phase 2 — Run every sanitizer selection clean

`collider check address-sanitizer`, `undefined-behavior-sanitizer`, and
`thread-sanitizer` run to completion. The address lane gains the
`MountConsumerTests` and `TextLayoutConcurrencyTests` suites of
`NucleusReactRuntimeFabricTests`, and the thread lane gains a harness for
Fabric text measurement, because a release build compiled per file crashed that
test product with a segmentation fault while those suites were running.
Every report the lanes produce is fixed at its cause. Phase 10 of the
[NitroUI platform plan](nitro-ui-platform-plan.md) deletes those suites with
React Native, so a cause that lies in NucleusUI's text layout keeps a
NucleusUI test in the lanes.

Gate: all three selections pass on the Linux role.

## Phase 3 — Run sanitizers on protected main

The three sanitizer selections are ordinary identity-keyed tasks of the
`verify-linux` job: a sanitizer lane re-executes when an input it reads
changes and is otherwise fetched as a pass record from the product store. Each
selection builds in its own SwiftPM context, so it leaves the release lanes'
build state untouched.

Gate: two consecutive protected-main sweeps pass with the sanitizer lanes
included, and the run manifests record the time the lanes add to a sweep.
