# Sanitizer lanes plan

Status: active.

## Invariant

The address, undefined-behavior, and thread sanitizer lanes build and run on
both Linux architectures from the same Swift target SDK as every other Linux
lane, and protected main runs them. The Linux Swift SDK carries the sanitizer
runtimes of the exact compiler release it pairs with, so the driver accepts
`-sanitize=` for every Linux target and a sanitized binary links against
runtimes built with the instrumentation it was compiled with.

## Phase 1 — Carry sanitizer runtimes in the Linux Swift SDK

The SDK build acquires the official Swift.org toolchain archives of the pinned
release for aarch64 and x86_64 on the host, verified by digest beside the
bootstrap compiler the arm64 builder already pins, and copies their Linux
compiler-rt sanitizer runtimes (`libclang_rt.asan`, `ubsan_standalone`,
`tsan`, with their `.syms` and preinit objects) into the SDK's Clang resource
directory for each target. The runtimes' Clang version is checked against the
SDK's compiler release when the SDK is assembled.

Gate: `collider build swift-sdk` produces an SDK in which a sanitized test
product for each sanitizer compiles, links, and reports a deliberate fault on
Linux arm64 and Linux x86_64.

## Phase 2 — Run every sanitizer selection clean

`collider check address-sanitizer`, `undefined-behavior-sanitizer`, and
`thread-sanitizer` run to completion. The address lane gains the
`MountConsumerTests` and `TextLayoutConcurrencyTests` suites of
`NucleusReactRuntimeFabricTests`, and the thread lane gains a harness for
Fabric text measurement, because a release build compiled per file crashed that
test product with a segmentation fault while those suites were running.
Every report the lanes produce is fixed at its cause.

Gate: all three selections pass on Linux arm64.

## Phase 3 — Run sanitizers on protected main

`collider verify all` includes the three sanitizer selections. Their builds use
their own persistent workspaces, so they leave the release lanes' incremental
state untouched.

Gate: two consecutive protected-main sweeps pass with the sanitizer lanes
included, and the run manifests record the time the lanes add to a sweep.
