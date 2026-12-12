# Collider build qualification

## Invariant

A reuse contract is a row of the invalidation matrix that a check holds on
every change: it names what a change must reach and what it must leave. A
stale hit blocks further reuse, so a row that must reach a key and does not
is a failure, never a recorded exception. A build measurement compares runs
of one selection on one host from caches the trial controls. The
[build performance plan](collider-build-performance-plan.md) owns the work
these checks qualify.

## Invalidation matrix

Each row changes one thing about a checkout and states the keys it must
reach and the keys it must leave. `TestInvalidationMatrix` in
`collider/internal/framework` holds every row on a fixture checkout that
carries Collider's own recipes beside a small product, deriving keys with
`plan.Keys` and no compiler, so it runs with Collider's Go tests on every
change. A row models what a compiler would write in one of two ways: every
output follows its producer's key, the widest a change can reach, or a
framework's interface and binary module stay as they were, which is what
the compiler writes for an edit its clients cannot see.
`TestADeclarationReachesOnlyWhatReadsIt` in `collider/internal/catalog`
holds the declaration rows on the real catalog,
`TestEveryKeyDerivesFromTheDeclarations` derives every key of the catalog
without a store, and `TestResolutionsAgree` requires each task's key and
its run to read one description on both roles.

| Change | Reaches | Leaves |
| --- | --- | --- |
| None, or documentation only | Nothing | Every key |
| Private body, compiler inputs unchanged for clients | The framework's compile and library on every role and configuration, the links of programs above it, their lanes | Every program's objects, every other framework's compile, the public-interface checks |
| Public or package interface, serialized body | Every compile, link and lane that consumes the framework | Frameworks below it and beside it |
| Test source | That suite's objects, link and lanes | Every framework and every other program |
| Native dependency definition | The Linux tasks that ask pkg-config about it | macOS tasks, and Linux tasks that link no such library |
| Sanitizer runtime policy | The address lanes | Every build task and every other lane |
| Recipe source | Every task of the recipe | Tasks of recipes that do not import it |
| Planner, catalog, command and declaration sources | Nothing | Every key |
| Toolchain | The role that builds with it | The other role |
| Configuration flags | That configuration's tasks | Other configurations |
| Import on Linux alone | The importing module's Linux tasks and what consumes them | Every macOS key, the Android host, unrelated Linux frameworks |
| Import on every platform | The importing module on each role, and the package Android builds | Frameworks that do not consume it |
| Policy alone: a module stops being public | The public-interface check of each public framework that can import it, over the interface it already has | Those frameworks' compiles and every program's objects |
| Module move | The module's own tasks and their consumers | Everything else |

### On the real compiler

The model rows repeat on real sources by editing one file of a framework
and building the lanes above it. On the frozen Wayland Phase 5 sources,
with `swift-wayland/Sources/WaylandWire/Encoder.swift` and the wire and
loopback lanes beside the address wire lane, 47 tasks:

- A private edit to a function body executed 13 tasks: the module's
  compile in both configurations, its library and the three libraries that
  load it, the two runners' and the sanitized runner's links, and the three
  lanes. No objects task and no other framework's compile ran. The
  module's binary module, documentation and interfaces were byte-identical;
  only its objects and its source locations changed.
- A new `package` member executed 19 tasks: the same, and the compiles of
  the three frameworks above the module and the objects of all three
  runners.
- Restoring the source resolved all 47 tasks from the cache both times.

### Current excess reach

Excess reach stays in the matrix as the row's current bound.

- A native dependency's definition reaches every Linux task that asks
  pkg-config about that library, including compiles whose flags it leaves
  unchanged.
- A lane keys on every library its closure loads, so a private edit reruns
  each lane above the framework even when the test never loads the edited
  code.
- A private edit relinks every library that loads the framework, because a
  library's key names the libraries it links against by content.

## Equivalence of the split build

Compiling programs apart from linking builds the same code. For the
Wayland benchmark product on Linux, the executable and each of the 66
libraries it loads have byte-identical code and data sections whether the
combined or the split recipes built them, with the same needed libraries
in the same order. The bytes that differ are the build ID, debug
information, the Swift module hash, the symbol table's object file names,
and run paths that name a dependency's tree by its digest. The release and
AddressSanitizer lanes of the frozen Wayland selection pass, and the macOS
test lanes pass with the split link and its debug symbol collection.

## Measuring a build

A trial runs in a worktree of its own at the revision it measures, against
a cache named by `COLLIDER_CACHE`, while no other build, test or benchmark
runs on the host. It never touches the account's cache.

1. Seed a cache once with the products the selection consumes and does not
   measure, such as the Skia prebuilt and the third-party package sources.
   Remove its compiler module cache: the compiler binds one to its path, so
   a copy of it fails every compile.
2. Cold: copy the seed to a fresh cache, remove the worktree's `.nucleus`,
   build the selection, and keep the run record. Repeat.
3. Warm: build the selection again against the last cold cache, keeping
   each run record.
4. Read the samples with `collider report --trials RUN...`, which prints
   each measure's sample count, median, range and spread, and a
   nearest-rank 95th percentile only from twenty samples.

Build both sides of a comparison at one checkout path: outputs carry the
path, so builds at two paths differ in bytes that say nothing about the
change. Compare output digests of the same task across cold builds to see
what a clean build reproduces.

## Work removed in Phases 1–4

The first isolated trials exposed work that answered no question the build
asked. Each is gone, with the change that removed it.

- **Host comparison for every task.** Each task compared the host's
  installed packages and toolchains with its declarations by asking the
  package database again, which was nearly all of a fully reused run. A
  resolution reads each installed package once.
- **Recipe and source reads for every task.** Each key listed its recipe's
  Go sources and asked Git for its sources separately. A resolution reads
  each recipe once, and a plan reads the checkout's state once.
- **Combined compile and link.** A test product compiled its sources and
  linked in one action, so any change to a framework it loads recompiled
  the product. Programs compile into objects in one task and link in
  another.
- **Source locations inside the binary module.** A framework's module
  output carried its `.swiftsourceinfo`, which changes with every edit, so
  a private edit changed the module's digest and recompiled every client
  for bytes no client's object depends on. Locations are an output of
  their own, which only the editor reads.
- **The wrapped module object.** On Linux the compiler wraps a module in
  an object beside it, which the module output stored and nothing linked.
  The compile removes it.
- **A work directory with a random name.** Each resolution worked in a
  directory the compiler wrote into objects and debug information, so no
  two clean builds wrote the same bytes and every consumer took a new key.
  A resolution a checkout runs alone works in one directory, and every
  interface and binary module now reproduces across clean builds.
- **Waiting for a cache entry nobody stops using.** Tasks that found the
  toolchain's module cache missing each waited to install it alone; once
  one had, the rest waited until no compile held it. A waiting user shares
  the entry as soon as its holder does.
- **Lanes sharing machine-wide names.** Two lanes that run the compositor
  runtime suite at once each start an X server, and one took the display
  lock under `/tmp` that the other had just released and was checking for.
  A sandboxed test run has a `/tmp` of its own.
- **Directories of interrupted resolutions.** An interrupted resolution
  left its work directory in `.nucleus`. The next resolution to claim a
  directory empties it.

## Open

- **Clean build reproduction.** Across three cold builds at one path, 47
  of 146 object outputs still differed, which changed the keys of what
  consumes them. Third-party packages' source locations differ as well;
  only the editor reads those. The cause is not identified.
- **The checkout's path in outputs.** `#filePath` and the work directory
  put the checkout's absolute path in objects, and keys do not name it, so
  two checkouts on one machine share results whose embedded paths name
  whichever built first. Hosted runners build at one path. Phase 5 of the
  plan owns whether a key names the path or the outputs stop carrying it.
- **Measurements.** No build timings are recorded here. Phases 5–7 of the
  plan take their own with the procedure above, on the graph they change.
