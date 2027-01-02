# Collider architecture

## Invariant

Collider builds, tests, and ships Bitmeadow. It owns what no single build system
owns: the order of work across build systems, the keys that name every
product, the attested product store every machine shares, offline execution,
and the jobs hosted CI runs. It builds Bitmeadow's own Swift, C, and C++
modules itself, with `swiftc` and `clang`; SwiftPM, CMake, Ninja, Gradle, and
Bun keep their own source graphs, incremental state, and output layouts for
the products Collider delegates to them.

- **A task is named by its key.** A task's key covers everything that can
  change its outputs: its recipe's code, the sources and arguments it reads,
  the declared toolchains it uses, and the digests of the products it
  consumes. Two hosts that derive one key may substitute one's product for
  the other's.
- **Every machine fetches before it builds.** A task whose key names a
  verified product is fetched, a task this account built before is reused,
  and only a miss of the host's own role executes.
- **Only protected main publishes.** Products in the store carry a Sigstore
  proof that protected-main CI built them; a product without one is not a
  product.
- **Builds are offline.** Acquisition fetches pinned inputs on the host
  before any build action runs; a Linux build action runs without a network,
  in a root that holds pinned trees and its declared inputs and nothing else
  of the host.
- **Storage is reconstructible.** Deleting every Collider cache and build tree
  loses no authoritative input or output: a cold build reproduces every
  product from the checkout and its pins.

Collider is a Go module in `collider/`. `tools/collider` builds it from the
checkout through Go's build cache and runs it, so every clone runs its own
Collider; the `collider` command that `collider setup --install` puts on PATH
runs the launcher of the checkout at or above the working directory.
`collider setup --install` initializes missing submodules read directly by
the build. TracyBridge reads the Tracy implementation and headers. The
Android package resolves Swift Java and its JNI core from the checkout.
Setup preserves submodules that are already checked out.

## Roles

`collider/roles.json` declares the build roles: `macos-arm64`, built with a
declared Xcode under the [macOS confinement](#macos-confinement), and
`linux-x86_64`, built in roots of the
[Linux environment's](#linux-environment) pinned trees. A task names the one
role that executes its miss; a task with no role reads no toolchain, and any
host executes it.

Published keys use the declared inputs. A Mac that holds the declared Xcode
and a sealed system volume builds under the declared keys and, in
protected-main CI, publishes. A Mac that differs, such as a developer's
with only a newer Xcode, builds under keys of its own toolchain and keeps
those results in its local cache. Its other tasks still fetch published
products, because their keys are the declared ones. Publication and
reproduction refuse a host that differs from its role.

A host that derives the declared keys builds nothing protected main has
published: it fetches each product by its key, and executes only the tasks
its own edits change and the few keyed on the host itself. A first clone of
an unedited revision therefore compiles nothing.

A Linux build's key names no fact of its host. Its actions see the trees of
their root and the inputs they declare, so every Linux x86_64 host that can
start a root derives the declared keys and writes the declared bytes,
whatever its distribution installs. The role declares host packages only
for what it starts on the host itself: the lanes that need a display, a
seat or a GPU's own driver, the suite that starts sessions, whose
supervisor starts the host's bus daemon and reads its AT-SPI
configuration, and the Wayland benchmarks, which measure
the host beside its own input and X11 libraries. The toolchain's programs
load the host's curses, curl, SQLite and XML libraries, link with its
linker and read its C library's and GCC's development files, so the
language server and `collider run` need the same packages on a host that
is otherwise clean. A hosted runner holds the declared
packages and none of the development packages, so a task hosted CI runs on
the host names every package its programs load, start or read beyond the
base system. Such a task keys on the declared version of
each package it names, and a host whose package differs runs it under a key
of its own. A package declared without a Debian revision names a
compatibility baseline: every revision of that upstream version matches, so
a security update rekeys nothing.

`collider setup` compares the host with its role and installs what is
missing: the `collider` command and, on Linux, bubblewrap and the declared
host packages that are not installed. It installs no toolchain and replaces
no installed package; a newer one is the host's own. On macOS it reports
the declared Xcode, the Xcode the host selects and what the
[confinement](#macos-confinement) asks of the host. On Linux it checks what
a root needs of the host and names the remedy for each capability the host
lacks:

- bubblewrap 0.11.0 or later, which layers a root's trees;
- unprivileged user namespaces;
- on a kernel that restricts those namespaces by AppArmor, a profile that
  grants them to `/usr/bin/bwrap`, which is why bubblewrap stays a host
  tool: a copy elsewhere cannot configure its namespace;
- the user service manager, which starts a session test's delegated
  services.

The first Linux task a command executes checks the first three again and
refuses to run without them. Setup also reports the development packages of
the compiler and native trees. No build reads the host's copies. The
editor's compiler does, beside the pinned Swift toolchain, and so does a
program a lane or `collider run` starts on the host: any version serves, and
none enters a key. A host that is not Debian-based installs them with its
own package manager.

No host installs a Swift toolchain. `collider toolchain PROGRAM` runs a
program of the one the host builds with: the declared Xcode's by path, and
on Linux the pinned Swift tree's. The hygiene check formats with it on
both.

## macOS confinement

A macOS action reads the declared Xcode, the sealed system volume and the
inputs it declares, writes its own directory and reaches no network. macOS
grants a user no mount namespace, so nothing can show a path with another
meaning: the confinement is a Seatbelt profile that `sandbox-exec` applies
before the action starts, which every process the action starts inherits.
[`internal/process`](../../collider/internal/process/profile.go) writes the
profile from the declaration a [Linux root](#linux-environment) realizes
with mounts: what the action reads, what it writes and whether it reaches
the network. A recipe differs between the roles only where a path cannot
be remapped. The profile's text is part of the recipe, so changing it
changes keys.

- **Xcode.** [`internal/macroot`](../../collider/internal/macroot/root.go)
  finds the Xcode whose version and build `collider/roles.json` declares
  among the applications of `/Applications`, whichever Xcode the host
  selects and whatever `DEVELOPER_DIR` names. An action runs its programs
  by path. No recipe runs `xcrun`, a launcher of `/usr/bin` that resolves a
  developer tool, or `xcodebuild`. Xcode's program directories lead the
  action's `PATH`, so a build that starts a tool by name alone finds
  Xcode's own.
- **Reads.** The system volume without `/usr/local`, the application that
  holds the declared Xcode, declared sources, consumed products and the
  action's directory. No other Xcode, no Command Line Tools, no Homebrew,
  no `/Library/Developer`, no home.
- **Writes.** The action's directory and the Swift module cache a compile
  leases.
- **Environment.** A fixed set: a home and a temporary directory inside the
  action's directory, the system `PATH` behind Xcode's, the developer
  directory and SDK by path, and UTC. Nothing passes from the caller.
- **Paths in outputs.** Prefix maps write the checkout as `.` and Xcode's
  developer directory as `/Applications/Xcode.app/Contents/Developer`,
  wherever a host keeps either. The SDK goes by the name that carries its
  version. A key whose arguments name Xcode's files derives from that usual
  place.
- **Nested sandboxes.** A compile passes `-disable-sandbox` and SwiftPM
  `--disable-sandbox`: a macro's plugin or a manifest already runs inside
  the action's profile, and a second cannot be applied there.
- **Denials.** A denied read fails the action. Each command's profile
  carries a token, and after a failure Collider prints the kernel's denials
  that carry it: the operation, the path and the program that asked.

The system volume is an input no key names, because the system seals it.
The role therefore asks three things of a host, which `collider setup`
reports and the first macOS task a command executes checks: `sandbox-exec`
applies a profile, the authenticated root is enabled, and `/bin/sh` starts
`/bin/bash`, which `/var/select/sh` names. The authenticated root holds
`/System`, `/usr`, `/bin` and `/sbin` to the signed snapshot of the system
build. A Mac that has turned it off proves nothing about them: it builds
under keys of its own, and publication and reproduction refuse it. System
Integrity Protection is no requirement: it guards the running system and
parts of the data volume, and hosted runners, whose system volume is
sealed, run without it. The OS build stays out of keys, because products
come from Xcode's tools and SDK and the system supplies only what those
tools load. The reproduction sweep across runner image updates holds that
claim.

Three things stay on the host, as an application developer's Mac runs
them. A lane that needs an Apple GPU or the window server runs natively.
The Apple GPU lanes run under Metal's API and shader validation, where the
first fault ends the run. Only the lane that counts allocations goes
without, because validation allocates.
`collider lsp` and `collider toolchain` start the declared Xcode's
programs by path in the caller's environment, and `collider run` starts a
built program there with that Xcode's libraries. The
[Xcode selection step](../../.github/actions/select-xcode/action.yml)
selects the declared Xcode on a hosted runner. No task reads a host's
selection.

Xcode is installed under Apple's license and is never redistributed: it
stays a locally provisioned input that its version and build identify. No
build action runs the Metal compiler, which belongs to a toolchain that
Xcode downloads separately and no profile shows. An application that
compiles `.metal` sources through SwiftPM needs it on its own machine.

A guest system is not the design. `apple/container` runs Linux guests,
which hold neither Xcode nor Metal. A macOS guest pins the whole system at
the price of an image for each Xcode, paravirtual graphics that qualify no
Apple GPU, and a second layer of virtualization that GitHub's arm64 macOS
runners, themselves guests, do not provide. The manual marks
`sandbox-exec` deprecated and names no replacement for confining a
command, while SwiftPM and the Swift compiler apply it to manifests and
plugins themselves. Reopen the guest design if a macOS release removes it:
the capability check then fails every Mac clearly.

### Xcode and system updates

The role moves to another Xcode by one edit: the version and build in
`collider/roles.json`, which the keys, the survey and the selection step
all read.

1. Wait until every hosted `xcode-27` runner holds the new Xcode. The image
   rolls it out over days, and a job that lands on the older image cannot
   find it. Read the image from the `Runner Image` lines of the role's
   recent jobs, as [hosts that differ](collider-build-qualification.md#hosts-that-differ-from-their-role)
   records.
2. Install it on each developer's Mac under `/Applications`, under any
   name and beside the old one. Only the consumer check asks a host to
   select it.
3. Declare it. Every macOS task that reads Xcode takes a new key, and the
   Linux, Android and portable keys remain. Run the
   [confinement's check](collider-build-qualification.md#macos-confinement)
   on a Mac first: a new Xcode's tools may ask for a path the profile does
   not show, and the denial names it.
4. Protected main then builds the macOS role once and publishes the SDK
   version the changed bytes make. A Mac that still holds only the old
   Xcode builds under keys of its own until it installs the new one.

Returning to the previous declaration returns every key to the one its
products are stored under. A system update changes no key, because no key
names the system's build: the role declares only the system's major
version. An update must
leave the three capabilities standing, which `collider setup` shows, and
the weekly reproduction sweep rebuilds the stored products on the updated
image and compares their bytes. A new major system is a new declaration
and changes every macOS key.

## Linux environment

A Linux action runs in a root that holds its environment's trees, the
inputs it declares and private scratch, and nothing else of the host.
[`internal/linuxroot`](../../collider/internal/linuxroot/root.go) names the
trees and the environments recipes build roots from.
[`internal/environment`](../../collider/internal/environment/checkout.go)
owns the pins, the lock and the assembly, and no recipe imports it.

Thirteen trees hold Ubuntu packages and layer as a root's `/usr` and `/etc`,
the lowest first.

| Tree | Holds |
| --- | --- |
| `environment.runtime` | The shell, the core utilities, the root's accounts, the C and C++ runtime libraries and the shared libraries the Swift toolchain's programs load. |
| `environment.compiler` | The linker, the C library's headers and the one GCC installation whose C++ library and start files every Clang uses. |
| `environment.native` | The headers and libraries of the system packages the frameworks compile and link against, which the programs they make load when they run. |
| `environment.llvm` | The distribution's Clang, LLD and LLVM tools. |
| `environment.llvm-development` | LLVM 22's CMake packages, headers and libraries, which the browser's Swift runtime configures against. |
| `environment.tools` | CMake, Ninja, Meson, pkg-config, Git and Python. |
| `environment.test` | What an isolated test starts, and what it loads beyond the libraries it links: the message bus, the accessibility registry, Xwayland and Mesa's software drivers. |
| `environment.java` | The JDK that compiles the Android project and runs Gradle. |
| `environment.node` | The JavaScript runtime Emscripten's tools and the Wasm checks run under. |
| `environment.icu` | ICU's headers and libraries. Hermes's `Intl` compiles against the headers and loads the libraries when it runs. |
| `environment.browser` | The shared libraries and fonts the pinned headless browser loads. |
| `environment.fonts` | The fallback font the Web application distributes. |
| `environment.unzip` | The program SwiftPM starts to unpack a binary target. |

Five trees are upstream distributions, each mounted whole at one path: the
Swift toolchain at `/opt/swift`, the Android NDK at `/opt/android-ndk`, an
Android SDK of the pinned platform and build tools at `/opt/android-sdk`,
Gradle at `/opt/gradle`, and at `/opt/maven` a Maven repository of exactly
the artifacts the Gradle project's verification metadata pins. A compiler
writes its own path into what it produces, so each path is the same on
every host.

`collider/toolchain/linux-environment.json` declares the package trees: the
dated Ubuntu snapshot whose signed indices resolve them, its suites, the
`amd64` architecture and its `amd64v3` variant, the archive's current pool,
and for each tree its packages, the trees beneath it and the links and
files generated into it. The variant is the archive's build of each package
for the [processor](#linux-processor) the products need. Its list names
every package of the architecture, with the baseline's file where the
archive builds no other.
A tree holds none of the packages of the trees beneath it, so a root
layers it only over all of them.
`collider/toolchain/toolchain-inputs.json` pins each upstream archive by
address and SHA-256. `collider environment pin` reads each suite's index
and accepts it only under a signature of the checked-in keyring, resolves
every tree's packages and their dependencies without what the trees
beneath it hold, assembles every tree, and writes
`linux-environment.lock.json`: what the declaration asked of the archive,
each package's version, path and SHA-256, and for each tree a digest of its
pins beside the digest of its bytes. Pinning an unchanged declaration
writes the same lock. Review the lock's change as a dependency update, by
the [update procedure](collider-build-qualification.md#linux-environment-updates).

A task that reads a tree consumes the digest the lock declares of it.
Every role reads that digest from the lock, so a Mac derives a Linux
task's key without the tree's bytes and no run looks a tree up in the
product store. A lock answers only the checkout it was written for, and
planning refuses any other until `collider environment pin` has run. A
declaration that asks the archive for another snapshot, suite, package or
layering has no lock at all. A tree whose upstream pin, Maven pins, links
or files changed has no declared digest, and only the tasks that read it
are refused. A tree's pins therefore reach exactly the tasks whose roots
hold that tree, on every role alike.

No tree is published, because [their terms](../distribution/source-and-product-licensing.md#build-inputs)
forbid or leave unreviewed the redistribution of what they hold. Each host
assembles a tree in its account cache when a task first reads it.
Acquisition fetches every pinned file by its digest, several at a time: a
package from the archive's current pool, and from the snapshot once the
pool no longer holds its version; a Maven artifact from the first declared
repository that serves its bytes. The assembly unpacks them, seals the
tree as its archive would extract and compares its digest with the lock's.
An assembly that differs is refused and not kept, so every host that holds
a tree under a digest holds the same bytes. The account keeps the tree
extracted and discards the files it was assembled from. No build hashes a
tree it mounts. `collider environment verify` assembles the trees from
their pins in scratch, compares each and any copy the account holds with
the lock, discards a copy that no longer holds its bytes, and keeps the
fetched files and no tree; `collider environment provision` assembles
trees in the account without a build.

[`internal/process`](../../collider/internal/process/root.go) starts a
root's command under the host's bubblewrap with every namespace unshared
and no network. The trees' `usr` and `etc` are read-only overlay layers,
an upstream tree is bound read-only at its path, and the root has its own
`/proc`, `/dev`, an empty `/tmp` and an empty home for the one account the
runtime tree names. The recipe binds what the action declares: the sources
it reads, read-only, and the task's directory, writable. A compiler reads
the checkout at its own path and maps that prefix out of what it writes; a
tool that records the paths it reads and cannot map them reads the checkout
at `/mnt/bitmeadow`. Only an acquisition step, a pinned tool fetching what its
own pins verify, is given the host's network, resolver and certificate
authorities.

An environment names the layers and mounts of one kind of action, and a
recipe wraps its task in the environment's `Reads`, which keys the task on
those trees and takes every host tool from it. `Compile` holds the runtime,
compiler, native and tools trees with the Swift toolchain; `System` holds
the distribution's Clang instead of the Swift toolchain, whose `clang`
would otherwise be found first; `JavaScript` holds the distribution's
Clang, the tools and the ICU tree without the native tree, so Hermes keeps
its key when a framework's system package changes; `Cross` holds the runtime and the Swift
toolchain for a target whose SDK the recipe supplies; `TestRun` holds the
test tree over the native tree and the trees beneath it, with the Swift
runtime, so a test loads the system libraries its program was linked
against, and a lane whose programs hold Hermes adds the ICU tree, which
Hermes loads when a runtime starts; the Android environments
add the NDK, and for the Gradle build the JDK, the Android SDK, Gradle and
the Maven repository; the Web environments run the recipes' own pinned
compilers on the tools and Node trees. A change to an environment is a
change to `internal/linuxroot`, which every recipe that builds a root
imports, so it revalidates each of them.

### Linux processor

Every Linux product needs an x86-64-v3 processor and says so.
[`internal/linuxroot`](../../collider/internal/linuxroot/processor.go) names
the level once. The framework recipes compile Swift, C and C++ for it, and
the Skia build compiles Skia for it. The environment takes the archive's
packages built for the same level, so the start files and static libraries
a link takes in need no more and no less. A build host needs the processor
too, because the environment's tools are those packages.

A link marks its image as needing the level, in the GNU properties the
loader reads before it runs any of the image's code. On a lesser processor
the loader refuses a marked program or library and names the reason. The
framework recipe reads every image it links and fails unless the mark names
exactly the level. No mark shows a link that left it out. A higher one
shows that the environment's packages need more than the products declare.

An application developer links the SDK with their own toolchain, on
a system whose start files may mark nothing. Clang has no flag that marks
an object, so the Skia build compiles the mark into every C and C++ object
and afterwards reads each object that holds code. The GNU linker gives a
program the marks of the objects it takes in. LLD drops them, so the SDK's
archive also holds a check of the processor that every program links and
runs first. The [consumer check](#operation-classes) requires it in
programs of both linkers.

Lower the level to x86-64-v2 when a machine without AVX2 enters
[hardware qualification](../desktop/compositor/compositor-hardware-qualification.md)
as a configuration to support, or when the render benchmarks built both
ways show no gain from v3. Changing the level changes the constant and the
declaration's variant together, and every Linux key.
[Qualification](collider-build-qualification.md#linux-processor) records
what the level changed.

### Operation classes

Every operation of the Linux role has one of four classes, which fix who
supplies what it reads.

| Operation | Owner and inputs |
| --- | --- |
| Bootstrap and acquisition | The host. The launcher starts `bash`, `awk`, `git`, `curl`, `shasum` and `tar` and reads the CA certificates. It downloads the pinned Go and builds Collider without cgo, so the program is the same whether or not the host has a C compiler. Collider starts `git`, `bwrap` and `systemd-run`, downloads, and verifies archives and attestations itself. |
| Compilation, packaging and isolated tests | A root: read-only verified trees, declared sources and products, private writable scratch, explicit outputs and no network. It holds no device of the host: a lane's Vulkan loader finds Mesa's software driver in the test tree, and its result holds on every host. |
| Device and session tests, and benchmarks | The host, for the render node, the display, the seat, delegated services and the drivers a user runs, with the Swift runtime from its tree and the packages the role declares. A result binds to the digests it tested and to the host's facts. |
| Applications | The host: `collider run` and the language server, each with the Swift toolchain from its tree. |

The macOS role keeps the classes. Its bootstrap and acquisition are the
host's, with the pinned Go, Git and the search for the declared Xcode. Its
compilation, linking, packaging and isolated tests run under the
[confinement](#macos-confinement). Its Metal and window server lanes run
on the host and bind their results to the digests they tested. Its
applications and consumers are the three things the confinement leaves on
the host.

### Mac release frameworks on a newer Xcode

A local release build checks for the declared, attested framework first.
Reuse native headers, objects and libraries directly. Compile each Swift
package interface with the host compiler in dependency order. Key that
local module on the original interface, compiler, reload recipe and imported
contracts. Keep the extracted interfaces leased under content-addressed
paths in the account cache. Swift stores those paths in the binary module.
The declared product still supplies the other outputs, including direct
import evidence. Check that evidence on every hit.

Build from source for a missing product, a testable import that needs
internal declarations or a package interface the new compiler rejects.
Record the rejection with the framework. Verification or transfer errors
fail the build. Keep source builds for debug and sanitizer configurations.
Linux continues to require the role's Swift runtime and system headers for
binary reuse. Publication and reproduction always use the declared tools.

### Browser Wasm

The [Web application SDK](../platforms/web/web-platform-qualification.md#threaded-sdk-delivery)
uses one pthread ABI from `web.swift-sdk` through JavaScriptKit, Skia,
frameworks, bridges and the final client link. Seal the compiler, objects,
worker bootstrap and application builder together in `web.distribution`.
Both packaged browser checks consume that archive. The `web.threads.*`
controls reuse the matching runtime and libraries. Select the physical
measurements `web.threads.measure` and `web.threads.startup` explicitly.
Keep portable WASI comparisons independent of the application build.

The Linux role owns the [portable consumers](../../collider/internal/wasm/command.go)
`wasm.input`, `wasm.geometry`, `wasm.time`, `wasm.paint`,
`wasm.synchronization`, `wasm.diagnostics`, `wasm.resources` and
`wasm.foundation`, plus `wasm.frame` and `wasm.app`. The catalog
follows unconditional Swift imports in dependency order. A
`wasm.module.<name>` task compiles each framework once and supplies
separate module and object outputs. Compilation reads dependency modules.
The command reads the modules and objects of its full closure and
statically links the consumer for `wasm32-unknown-wasip1`. A consumer
change leaves all framework compiles reusable.

The frame consumer links a reactor. Chromium initializes it once, calls
Swift to submit work and returns through the microtask queue to complete
it. Its roots are frame planning, rendering contracts and text metrics.
There is no font service, drawing backend or host event loop in the link.
The application reactor alone consumes [wasm.javascriptkit](../../collider/internal/wasm/bindings/kit.go).
That task supplies Swift modules, C headers, objects and the matching
JavaScript runtime from one verified archive. The app exposes the Swift
entry and packages the runtime alongside its Wasm output. The comparison
reads both digests and the app-only driver. Editing the driver reruns
just the app comparison. The other eight consumers run to exit.

All first-party modules compile with the `Bitmeadow` package identity.
Public libraries such as diagnostics need this to use package-only
dependencies. Only the internal time, synchronization, frame, app and resource fixtures share
that identity. Public fixtures and the shared `FoundationClient` library
compile as external clients on both targets.
Package identity enters the keys. Only the cross-builds read the Wasm
SDK pin. The Swift release supplies
the compiler and linker. Acquisition verifies the archive before
isolated extraction. Lease one installation per archive digest in the
environment cache and mount it read-only at the original sandbox path
for each compile and link. Only the task's own outputs are writable.

The separate [execution check](../../collider/internal/wasm/check/check.go)
consumes the Wasm bytes, Linux modules and libraries, and consumer source.
It checks runtime imports and memory before running pinned headless Chromium
and compares output with the native consumer. The loader and browser
digest enter only the comparison key. These tasks belong to the Linux tests job.
Changing the runner policy leaves the cross-build reusable. See the
[qualification record](../platforms/web/web-platform-qualification.md#swift-and-collider).

The Linux catalog exposes [browser build products](../platforms/web/web-platform-qualification.md#browser-build-products)
in protected CI. Select `web.distribution` to build the SDK's archive and
`sdk.package.web` for the package `sdk.release` joins. Threaded probes
require exact local selection.
Share the Swift compiler product between the runtime, bindings and
application builds. Mount the digest-pinned Emscripten installation
read-only. Give each workspace invoking the driver a writable copy of
the cache at its original path. Release private staging trees after
archiving their outputs. Preserve files referenced by shared module
caches until the entire command completes.

Applications build and run outside this repository. Collider neither
serves nor drives them.

The [browser application host](../platforms/web/web-platform-qualification.md#browser-application-host)
extends the Emscripten graph. Compile its package module once
from the declared Swift dependencies and JavaScriptKit. Application
assembly links the host object with the selected renderer. The host
does not compile the renderer's C++ headers. Native platform declarations
and the independent Wasm reactor tasks remain unchanged.

## Dependency maintenance

Acquire pinned inputs on the host. Prefer immutable, retrievable upstream
artifacts and verify their revision or digest before use. Review the
actual resolved input and its consumers together. Remove pins with no
build consumer. Investigate any difference between declared and resolved
versions. Recheck generation, linkage and external consumption after
updates. Record runner image and toolchain inputs in the relevant task
identity. See the [native library policy](../architecture/bitmeadow-runtime-architecture.md#toolchains-and-artifacts)
for Skia and CEF.

## Tasks and keys

`internal/catalog` assembles every task, producers before consumers. The
catalog is one value built in one place, with no registry and no `init`
function. Each domain package exports the constructors of its tasks and
owns their recipes, and `internal/plan` resolves, executes and publishes
whatever a command selects. A command selects tasks by shell patterns over
their names. A lane is a task like any other, told apart by its name:
`collider test LANE` selects `test.LANE`, and its `--filter` and `--skip`
enter only the keys of the lanes they narrow. A task
declares its name, role, needs, recipe package, outputs, tools, inputs, and
run function (`internal/task`); its build group gathers the tasks hosted CI
builds in one tree, and its hardware names what no hosted runner has. A
task's outputs follow its key: two executions of one key write the same
bytes. The exception is declared. A measurement records what one run
observed, such as how long its work took, so no other task reads it and
no reproduction repeats it. A
task that holds a machine resource, such as the test seat's virtual
displays and input devices, executes only while no other task holding it
does, in any checkout of the account; holding schedules a run and enters no
key.

An optional [RenderDoc capture](../graphics/native-render-qualification.md#renderdoc-captures)
adds a unique output directory and local library path to the selected
Linux GPU lane's key. Only the compositor renderer test process loads
the explicit Vulkan layer. The host supplies RenderDoc at execution,
outside every build root. Capture files stay under `.bitmeadow/renderdoc`
and no product consumes them.

The [Windows Dispatch experiment](../../collider/internal/fixture/testdata/windows/README.md#scheduling-controls)
uses Linux task execution with a Windows x64 target. Local `plan`,
`build` and `explain` accept the exact name
`dispatch.windows-x86_64.desktop`. Wildcards alone, hosted plans and
publication exclude it. Only this task requires the provisioned Windows
SDK. The recipe reads it through a read-only mount and packages only
Dispatch and BlocksRuntime libraries, headers and their license.

A key is the SHA-256 of a canonical description of:

- **the recipe**: the Git blob of every non-test Go file in the recipe's
  package and the Collider packages it imports, of those Go builds for the
  system of the task's role. A task of no role runs on every host, and its
  recipe holds every system's files. `internal/task`, which holds
  only declarations, and `internal/acquire` and `internal/cache`, which
  deliver only bytes their pins fix, are left out, so changing them rebuilds
  nothing. `internal/layout` is in every recipe's identity, though no
  recipe imports it. It names the checkout directories in which the
  planner gives a run its paths: where a task executes and where the
  trees it reads are extracted. A compiler writes those paths into what
  it produces, and the product store outlives a Collider, so renaming a
  directory rekeys every task;
- **the inputs**: the Git blobs of the sources the task reads, gitlinks for
  pinned submodules, and its arguments. A module that compiles upstream
  code in place declares the submodule directory it includes from, and
  its compile keys on the files the submodule's working tree holds there;
- **the toolchains**: the declared versions of every tool the task names,
  which is Xcode on macOS and, for a Linux task that runs on the host
  itself, the host packages it loads;
- **the consumed products**: the digest of every producer output it reads,
  and of every [environment tree](#linux-environment) its root holds, as the
  lock declares it.

`collider plan` shows each task's key, state, and canonical inputs, and
`--results` writes them as JSON.

A dry resolution reads the Git index, changed paths and untracked names
once per checkout, including each selected submodule checkout. Literal
selections share that inventory. Read a working file's bytes only on its
first selection. A resolution that executes tasks queries each selection
as its task resolves so earlier tasks cannot leave it with stale inputs.

A declaration is no part of a recipe. `internal/modules` holds what the
checkout declares and nothing that runs; no recipe imports it. The catalog
resolves the declarations: it hands each recipe the graph, and the recipe
describes, for each task, exactly what that task reads of it on its role and
in its configuration: its sources' membership, the settings that apply on
its platform in declared order, the modules on its search paths, the units
and system libraries it links, the programs a lane runs. That description
is the task's argument, so the key hashes it, and it is the only thing of
the declarations the task's run is given. A declaration therefore reaches
exactly the tasks whose description it changes: an import on Linux alone
leaves every macOS and Android key as it was. Sets are sorted, sequences
keep their order, and a description names no path outside the checkout.
`plan.Keys` derives every key of a catalog without a store, from assumed
output digests; Collider's tests use it to hold the
[invalidation matrix](collider-build-qualification.md#invalidation-matrix).

#### Compile plans

A framework compile's description is its plan: the root its commands see,
the modules it loads, every compiler command with its arguments, the files
it starts with and what becomes of the outputs (`internal/compile`).
`internal/framework` derives the plan when the key is derived, and the run
receives the text that was hashed and nothing else. The compile's recipe is
therefore the code that executes a plan, which is `internal/compile` and the
package of its role that opens a host: `compile/linux`, `compile/macos` or
`compile/windows`. The code that derives plans is in no compile's key. A
change to it, or to a declaration, reaches a compile exactly when it changes
that compile's plan.

Two rules keep the key complete. Whatever decides an output is in the plan,
never in what the executor finds out: an executor that needs a fact of the
checkout gets it from the plan. Whatever only one host knows is a place the
plan names, such as `@{checkout}`, `@{xcode}` or `@{tree:PRODUCER}`, or a
list the executor expands, such as the flags `pkg-config` prints from
definitions the key holds. A plan names no host's path, so hosts that
differ in where they keep a toolchain derive one key.

The check of a public framework's interface runs from a plan too. The plan
names the public frameworks whose interfaces the check may load and the
modules the interface must not import, and the executor loads the interface
as a client that has nothing else. A sanitizer's build has no such check:
nothing ships it, and its interfaces are those of the build it instruments.

Links and test lanes key on `internal/framework` itself. An edit there links
and tests again over the same compiled products, which costs little beside
the compiles.

The planner checks domain rules before selecting work. It also checks
resolved imports on hits and fresh builds. A change to a direct edge that
leaves the compiler inputs unchanged reuses the observed imports. The
expected set follows the new declaration. A mismatch rejects the result
and blocks its consumers. A public framework's interface verification
has its own key over the policy, toolchain and compiled interfaces.
Use the same role-specific import closure for compiler search paths,
editor target dependencies and public interface inputs. A link-only
edge supplies neither its target nor that target's imports to those
consumers. A second path of imports still makes a shared dependency
visible. Links, runtime packaging and domain checks retain link-only
edges.

## Skia build configurations

Collider creates distinct Linux, Android, macOS and Windows prebuilts.
Each platform declares GN arguments, dependencies, tools and packaged
archives for its [one graphics API](../architecture/bitmeadow-runtime-architecture.md#platform-and-backend-independence).
Every one disables Dawn. Only the separate browser build enables it.

Resolve a concrete configuration from the execution target and ABI,
SDK and toolchain, drawing path, font provider, codecs and
other consumed capabilities. Keep the builder role distinct from the
target. Reuse the pinned Skia source and matching dependencies. Keep
only genuine invariants shared. Resolve backend options once, including
explicit exclusions, and reject unsupported combinations before building.
Do not generate a Cartesian product or infer the backend from the OS.

Key the resolved GN arguments, Ninja targets, dependency revisions,
tool identities, target inputs, recipe and packaged headers and archives.
Use the same resolved inputs for acquisition, offline builds and export.
Canonicalize unordered sets. Give coexisting configurations distinct task
identities. A single link image needs one coherent set of Skia symbols.
Track host shader compilers separately from target libraries and key
the actual shader inputs. Check [configuration changes](collider-build-qualification.md#graphics-configuration-changes).

## Frameworks

[Module declarations](../../collider/internal/modules/bitmeadow.go) are grouped
by the directory that owns each module. One graph orders them by
prerequisite, rejects cycles with an edge path and supplies the SDK,
editor, development runtime, tests and packaging. The order belongs to
the graph alone. Link units order by height, the longest chain of
imports beneath one, then by name. A unit's members stay together and
order the same way. Where a module is declared and how its imports are
listed reach no dependency list, so regrouping declarations changes no
key. Two modules keep their relative order until an import beneath one
of them changes. `collider graph MODULE [DEPENDENCY] --platform linux` explains
a shortest path and lists affected roots. Select `macos` or `android` for
the other targets. `--json` includes the closure, direct edges, owner
paths, public surface, native modules and link units.
Use `collider plan` and `collider explain` for action inputs and actual
reuse. Declared test reach alone says nothing about execution.

The Linux session and compositor install from `runtime.linux-x86_64`.
The native shell and its PAM helper install from
`shell.runtime.linux-x86_64`. Each program is one image holding its
frameworks, Skia and the Swift runtime, built in the `deployed`
configuration: without test access or library evolution, and
[optimized across modules](collider-build-qualification.md#static-programs-and-the-swift-runtime).
It loads only system libraries. Debug and sanitizer runtimes keep shared
libraries, which each prefix then carries. Tests, benchmarks and editors
build in `release`. Both prefixes use the same framework producers. `collider run` and
the session test lanes extract the shell under `shell/` and link the
default executable into `bin/`. Each lane consumes both archive digests.
`collider run` starts the session on this machine's seat from the
runtime of the selected build: debug, Tracy, a sanitizer, or under
Valgrind. `--profile` records the session with the Tracy receivers and
summarizes the capture. `collider build runtime.tracy.linux-x86_64
shell.runtime.tracy.linux-x86_64` builds what it installs without starting
a session. Hosted CI builds the default runtime and the
receivers. Starting a session needs a seat and stays a developer check.

A [third-party package](../../collider/internal/modules/packages.go) is
one commit of a remote, and `package.<name>` exports its tree. A release
names its tag's commit. A fork the repository pins as a submodule names
its remote, and its task keys on the gitlink alone, so no host needs the
submodule checked out. The tree holds a package's own submodules only
where the declaration names them, each at the commit the package pins.
Nitro's fork carries Hermes as a submodule for upstream's tests, and that
one stays out: Nitro compiles against the Hermes tree Collider builds.

A module that declares `Hermes` compiles against that tree's headers, and
so does whatever imports it. Nitro's C++ core links into `BitmeadowHermes`,
the one unit that holds the Hermes archive whole, as `BitmeadowSkia` holds
Skia. Hermes exports JSI and hides its VM, so every other unit reaches JSI
through that library. A build names its Hermes tree as it names its Skia
prebuilt. Tests and the editor use the release flavor.

A Swift library that declares a compatibility header writes
`<Module>-Swift.h` beside its interface, and a C++ module that imports the
library reads it there. Such a module calls into Swift and reaches Swift
metadata the library keeps to its own image, so it declares the library's
unit and links into it. Nothing imports that C++, and a unit links every
member, so a build that reaches one member of a unit compiles them all.
The Swift driver links a unit that holds Swift, wherever the Swift stands
among its members. A C module publishes `include/`, or the directory its
declaration names as its public headers.

A module Nitrogen generates is four parts that link as one unit: the shared
C++, the C++ its Swift reads, the Swift, and the bridge. The shared C++
calls what the bridge defines, so they cannot be separate libraries. The
fork's two test modules build this way from their `@Bitmeadow` output, for
tests alone.

`nitro.tests.<role>` bundles upstream Nitro's standalone tests with the
fork's own bundler on a pinned Bun. It reads the registry packages the
fork's `bun.lock` pins, each fetched by its SHA-512 on the host and
unpacked where the lockfile installs it, and links the fork's own packages
as a workspace does. Nothing runs `bun install`. A lane that declares a
fixture reads that task's tree at `BITMEADOW_TEST_FIXTURE`:
`test.NitroUpstreamTests.<role>` runs the bundle's suites in the main
actor's runtime against the two test modules. A suite that creates that
runtime supplies its runner: on Linux the runtime's thread is the main
thread only under the main run loop.
A module that declares `Dispatch` compiles its C++, and that of its
importers, against libdispatch's headers, which come with the Swift
toolchain on Linux.

Validate names on the complete graph before selecting a workload.
Public declarations and upstream packages supply their own identities.
Private modules use [domain names](../architecture/bitmeadow-runtime-architecture.md#product-identity).
Reject unexplained product prefixes and case-insensitive collisions
between modules or between executable outputs.

Each first-party module declares its domain beside its path. The
[policy](../../collider/internal/modules/policy.go) holds the closed set
of domains and the imports each one permits. A package supplies the
provenance of the modules Bitmeadow imports from it. Reject a missing or
unknown domain. Tests, clients, fixtures, benchmarks, test support,
smoke programs and harnesses declare `validation`. A module that serves
only some targets declares the targets whose shipping products can reach
it. `Platforms` selects where a test suite or executable builds, and an
edge's platforms condition that edge alone. Neither makes a module
eligible to ship, so a test can cover a library on a target where no
product ships it. A module's directory and spelling grant no access and
determine no target support. No task reads either declaration: an
ownership edit changes no key.

Each [owner](../../collider/internal/modules/bitmeadow.go) names a
directory and declares the modules it holds. Catalog construction checks
[placement](../../collider/internal/modules/layout.go) from the
declarations. A module lives under the most specific owner that declares
it, beneath any subgroups, in a category and a directory of its own
name. `Sources` holds everything but test suites and `Tests` holds the
suites. `Tests/Support` holds the libraries tests share. `Tests/Fixtures`
and `SanitizerHarnesses` hold validation programs. `Benchmarks` holds
benchmarks and their support. No module's directory contains another's
unless it excludes that directory on every target. The bindings and
`integration-tests/` keep the arrangement their generators and outside
consumers require, so only the owner's root places their modules. A
directory places a module and grants no dependency access.

Collider's tests compare the declarations with the files a build reads,
those Git tracks and those it does not ignore. Each module's directory,
exclusions, resources and pinned checkout exist. A system library has a
`module.modulemap` at its root and a C library has public headers. Every
Swift or C-family source, header and module map under a category
directory belongs to a declared module or to an external package root,
the directory of a `Package.swift`. Each generator's committed roots
hold files. No two paths differ only by case.

The [domain rules](../../collider/internal/modules/policy.go) apply to
each consumer, including link-only edges and runtime helpers. Portable
values and controls cannot select a graphics backend. The `execution`
domain decides how prepared frames run. It reads model values, reaches no
drawing, device or desktop module, and frame planning cannot import it.
A binding cannot import its client. The compositor cannot acquire the
application host or Wayland client through another owner. The
`javascript` domain runs a JavaScript runtime and its event loop over
Hermes and Nitro, and imports packages alone: what a runtime draws or
which host drives its frames is its consumer's. Keep test helpers out of
production.
The shared GPU mechanisms, public GPU product and desktop renderer remain
independently usable. No edge bypasses the domain rules. The Wayland
adapter imports normalized input and the Xwayland adapter. Only those
owners reach the native input and XCB bindings. Compositor policy cannot
import either adapter or a drawing backend. Display planning uses model
values, and the Linux display backend cannot import window policy.

Session messages and control messages depend on model values. Channel
transport depends on the messages. Service clients cannot import their
servers, and shell views depend on UI alone. Compositor policy reads
session messages without the channel transport.

Native hosts drive lifecycle and call their platform presentation module.
Only the presenter reaches the drawing backend and its native device API
on that path. The Linux presenter also assembles text services. Linux
accessibility projects UI state onto D-Bus independently of presentation.
It uses the leaf instrumentation module to time publication, projection
and delivery and count events. No accessible text enters a trace.

A first-party Swift source import requires an active direct declaration
on that target. A re-export permits clients to use the vocabulary. An
explicit import of its defining module still needs its own edge. For
debug, release and each sanitizer configuration, compile with the
module's search closure. After compilation the Swift compiler reports
active imports from the same files, including generated sources.
Compare first-party and pinned package names against source edges.
System modules and implicit overlays stay separate. Clang dependency
files identify reads of staged headers. A link-only edge contributes no
compiler search path. An executable dependency supplies a runtime helper.
The Android host reads the destination Swift Build source lists after
JNI generation and checks them with the cross-compiler and target SDK.
Preserve the original compiler error when a source fails.

Where `internal/framework` builds a library, for Linux, macOS or Windows,
its object, separately emitted module, interface checks and import report
are each an action that starts the compiler's frontend itself. It lowers
the library's options to the frontends the pinned driver would start, in
its order, and refuses an option it has not qualified. It never falls back
to the driver. Programs and test suites compile this way too: a frontend
for each of a suite's four batches or each of a program's sources, one
that emits the module the debugger reads, and off macOS one that wraps
that module into an object to link. A first-party library compiles whole
wherever it is optimized or sanitized. The debug configuration, which only
local work builds, gives each of its sources an object of its own and up to
16 sources to a frontend. The number of frontends follows from the sources
and never from the host's processors, so hosts derive one key. No build
reads the jobs the driver prints, which can hold shell quoting, response
files and comments: only the
[comparison of the two](collider-build-qualification.md#swift-frontend-comparison)
does. `swiftc` still links programs and checks that a public interface
loads, and it compiles what is built for two targets:

- **The web and WASI.** The driver starts one frontend for each module,
  which writes the object and the module together, so a frontend started
  directly would give the scheduler nothing more to run. The compiler is a
  pinned development snapshot, whose options would need qualifying at every
  update. `web.frameworks` starts each module once those it reads are
  built. Reconsider when a consumer there needs a module before its object.
- **Android.** SwiftPM and Swift Build own the host, SDK and application
  compiles and start the driver themselves. Collider starts it for the
  pinned SwiftJava modules alone, a chain that one module nearly fills.
  Reconsider when Swift Build accepts planned frontends or a second large
  module joins that chain.

Reconsider either if the driver stops making progress there, as it
[once did on Windows](collider-build-qualification.md#role-trials).

A public framework must load in an external consumer with only supported
public interfaces and system modules. Check its printed imports and load
the interface with the compiler in a fresh cache without access to binary,
package or private modules. This checks serialized bodies, constraints,
re-exports and defaults.

The [native Swift deployment plan](native-swift-deployment-plan.md)
tracks the transition from interface keys and cross-compiler reuse to
matching compiler and module inputs. The current rules follow.

A Swift framework compiles with library evolution and
`-package-name Bitmeadow`. First-party compiles also write the normalized
`imports` evidence. Its clients' compiles key on its
`interface`, which library evolution makes a complete description of what
they may depend on, and load its binary `module`. On macOS, first-party release
framework compiles consume a `contract` fingerprint over all interface files.
It excludes the Apple compiler build comment and the patch number in the
ignorable interface compiler version. Preserve the major and minor versions,
all other flags and every declaration and serialized body. Keep the original
`interface` archive intact for the compiler and public checks.
The compiler omits
`.swiftsourceinfo` from shared products because it records absolute
source paths and timestamps. An executable or a test suite builds in two tasks.
Its `objects` task compiles its sources, each into its own object, against
the binary modules of what it imports, which a `@testable` import needs, and
keys on those. Swift test suites compile with `-Onone` in up to four
fixed batches, preserving the configuration's defines and sanitizer.
Release libraries, helper executables and benchmarks retain `-O`.
A suite measuring its own generated code retains the configured optimizer.
GPUMetalTests measures allocations in its encoding loops.
LinuxHostIntegrationTests samples motion while scanning each
captured frame for content and tab-bar pixels.
Its link reads the objects, the libraries, and the
executables launched by the program or its linked libraries. Place each
helper beside the program once. Its private dependencies stay out of the
program's compile and link inputs. A private edit to
a framework changes its objects and its library and leaves its interface
and binary module as they were, so the programs above it link again, their
tests run again, and none of their sources recompile. A lane's key reads
its programs and every library they load, so a changed library reaches its
tests whether or not a program's bytes changed.

The [layout comparison](../frameworks/ui/native-layout-qualification.md)
uses a local release task selected by exact name. It reads the Swift
validation executable and its runtime libraries alongside three standalone
reference executables. The live and [solver comparisons](../frameworks/ui/native-layout-qualification.md#solver-comparison-inside-bitmeadowui)
run independent matched trials. Only the split Swift driver and its
libraries take placement timestamps during timing. Each report consumes
its own summary and samples. Only the local tasks require Cargo, Rust
and the provider builds. A new observation changes the measurement key
without rebuilding its inputs.

The catalog assembles test suites, benchmarks and sanitizer workloads
as lanes. The execution recipe in `internal/testlane` imports the build
model in `internal/framework`. Compiler and linker recipes never import
lane execution or session installation. Edits to either preserve build
keys. The development runtime installs executables, and the libraries of a debug or sanitizer build. Every Linux lane renders on one GPU: the render node
`BITMEADOW_TEST_DRM_RENDER_NODE` names, directly or by a link such as those
under `/dev/dri/by-path`, or else the GPU that drives the
console, or else the machine's only one. Its lanes run with the Vulkan
loader's `VK_LOADER_DEVICE_ID_FILTER` naming that GPU, so a machine's other
GPUs, such as one reserved for compute, never take a test's work; a lane
that needs a render node gets that GPU's.
Collider renders the SDK manifest from the same declarations (`internal/sdk`).
Use Swift tools 6.4 for first-party packages. Target version 27 on
macOS, iOS and iPadOS in framework builds, the SDK and their SwiftPM
consumers. The deployment target controls access to the Swift runtime
even with the same compiler. The [UIKit probes](../platforms/ios/ios-app-host-qualification.md#mobile-probe)
run on the Mac role. Their arm64 device and Simulator targets use separate
SDKs, triples, Skia archives, module interfaces and application bundles.
These local targets do not extend the published SDK.
The catalog declares one `sdk` configuration for both native roles. Each
builds its objects and links no library. Its
`PrivateNames` compiles each module outside the public frameworks under an
ABI name of its own. The `internal/applesdk` recipe packages macOS and
`internal/linuxsdk` Linux, and neither imports the other. What they share,
the selection of objects and names, is `internal/sdkarchive`.
It [compiles by role](../frameworks/native-framework-architecture.md#invariant):
public frameworks with library evolution and package optimization, every
other first-party Swift library without either. Both key on
imported binary modules. The Mac's display lane builds in it too, so its
frames are the ones an application built with the SDK draws. Each role ships
[one archive](../distribution/swift-sdk-distribution.md#macos-sdk) and the
public frameworks' textual interfaces. The separate source export for
DocC stays out of the macOS distribution.
Its development prefixes install public
interfaces beside the libraries selected for each prefix.
Each release role runs `sdk.surface` over the public textual interfaces
reachable from its products. The role's `sdk.release-check` compares those
API and ABI reports with the role's compressed baselines in `sdk/abi`.
Identical bytes require no diagnostic process. For changed
reports, require the original modules including re-export-only facades
and run Swift's semantic diagnostics. The release assembly depends on
both successful checks. Each package ships the reports, never the
baselines, which gain an addition only when a break replaces them.
`collider sdk baseline ROLE` lists a role's breaks and writes nothing;
`--accept` replaces that role's baselines. It stays apart from
`collider generate`, because regenerating must never accept a break. A
baseline edit reaches that role's check alone and leaves both slices and
both interface reports reusable.

On Linux, [`android.generator`](../../collider/internal/swiftjava/generator.go)
builds the pinned Swift Java tools separately from the Android SDK,
framework recipes and JNI sources. Resolve packages on the host, then
compile offline at a fixed mount path for reproducible Swift file literals.
Use unoptimized, stripped tools with the Swift runtime linked statically.
Link with GNU BFD and include the host C and C++ development packages
in the generator key. A different host ABI requires its own executables.
Keep the command, macro and SwiftExtract bundle together. The
[`android.bindings`](../../collider/internal/androidjni/bindings.go) task
reads that product by digest. The generator extracts JNI thunks and
Java wrappers separately for the application and qualification assemblies.
SwiftPM and jextract select the same source directories. The application
omits the scenario selector, injected failures and diagnostic calls.
[`android.swift-java`](../../collider/internal/androidjni/runtime.go)
reuses its macro executable to cross-compile the SwiftJava modules and
runtime with the Android Swift SDK. It reads no source of ours, so a JNI
edit reuses it. Only Android artifacts and generated sources enter the
bindings tree.

`android.sdk` builds a static SwiftPM product from Bitmeadow and AndroidJNI.
It combines those objects with reachable Skia members in `libBitmeadow.a`
and stages the public Bitmeadow interfaces, JNI link inputs and shared
SwiftJava library. `android.candidate` records the release AAR and each
native file by SHA-256 in `android-sdk.json`. The trusted task output
binds those bytes to the Swift compiler and Android Swift SDK archives,
target, ABI, API floor, NDK, JDK, Gradle and Android plugin. Before opening
the compiler an application's build checks the selected pair against that
manifest and the pinned requirements.
The Swift driver extracts autolink requirements from
both archives.
The generated Swift file calls the internal application's `main()` in its
own module. The CLI checks the static app archive for one Swift entry
and one C entry before linking with Swift and LLD. The SDK linker script
roots JNI methods reached by name. The export map keeps the app entry
and Swift implementation local to `libbitmeadow-android.so`. SwiftPM's debug shared link embeds its local PackageFrameworks path.
The final link must keep runtime search paths relative to the library.

`android.host` consumes the bindings tree and Android Skia,
then builds the destination package with SwiftPM and checks its imports
and JNI exports against the handwritten Kotlin and generated Swift
declarations. Both SwiftJava and the host link the same shared Swift
runtime. [Runtime staging](../../collider/internal/androidapp/runtime.go)
walks the arm64 ELF dependencies, resolves every non-platform library
from the pinned inputs and records its provider, unstripped input digest
and notices. The application packages the native files. The AAR owns
Java and Kotlin integration and contains no native libraries.
Local staging preserves unchanged files. A fresh runner
can reuse the verified bindings tree across renderer and host edits.
`android.project` verifies and packages the result with Gradle's
`verifyDebug`, offline from an empty home, against the Maven tree. The NDK,
the Android SDK, Gradle and the JDK are [environment trees](#linux-environment),
so no Android task reads a host's installation. The [native framework architecture](../frameworks/native-framework-architecture.md)
defines the public modules and the layer order.

The [Gradle tasks](../../collider/internal/android/project.go) separate
the release AAR, Swift application and APK. `android.aar` compiles the
application bindings and shared Kotlin sources. Gradle checks the release
classes and rejects native payloads and qualification code. Debug signing
keys and APKs remain private to each verification run.

`android.distribution` verifies the candidate, packages it with the SDK
launcher, Gradle inputs and notices as a ZIP and writes the SDK repository
descriptor. Collider builds no application against it: the
[samples](ci-architecture.md#package-qualification) do.
Collider and the CLI share [verified downloads](../../collider/internal/acquire/),
[tool archive installation](../../collider/internal/toolarchive/) and
[offline Maven assembly](../../collider/internal/maven/). Collider alone
stages [registry packages](../../collider/internal/npm/) from a Bun
lockfile. Each caller
selects its own store. The CLI does not open Collider's account cache.
The CLI shares native linking and runtime verification with the host build.

On Linux, `collider test android-emulator.linux-x86_64` uses the same
Gradle verification with a disposable signing key. The [guest lane](../../collider/internal/androidsmoke/emulator.go)
pins platform tools, emulator and Android 17.2 Google APIs image by digest.
KVM runs the x86_64 guest. Its native bridge loads the arm64 APK.
The guest draws on the host's GPU without a display, and the lane refuses a
software Vulkan device. The emulator allocates the memory it shares with the
guest: when the NVIDIA driver allocated it, ten of ten replaced views on an
RTX 4090 showed torn glyphs and pictures and missing curves.
The [device package](../../collider/internal/androiddevice/) leases
the extracted tools, assembles a temporary SDK and runs a private AVD and
ADB server. It tears down the guest before releasing the SDK leases.
Collider supplies the port assignments and serializes the lanes across
worktrees. The lane publishes only the pass record. The headless guest
checks correctness. Physical GPU and display behavior require the
[confirmed device lane](../platforms/android/android-swift-java-qualification.md#phase-3--qualify-on-device).
The [Android validation lane](../platforms/android/android-swift-java-qualification.md#vulkan-validation-on-the-phone)
shares the device lock. Its host action stages the pinned Khronos library
in the task's private smoke project before offline Gradle packaging.
`android-emulator-validation.linux-x86_64` shares the guest's lock and pushes
the x86_64 library into the guest, whose Vulkan loader is native. It first
marks the library so that the guest never unloads it. Otherwise each Vulkan
instance loads it at another address, and the guest's ARM translator keeps
calling what an earlier load had there. Applications then crashed within 27
replaced devices, and none did in 152 once the library stayed.

`collider bsp` serves the host role's release frameworks to SourceKit-LSP over
the Build Server Protocol, started through the checkout's
`.bsp/collider.json`. Each module is a target; preparing one resolves its
dependencies as `build` does, and each source's compiler arguments are the
ones its compile passes, against the dependencies' extracted binary modules
under `.bitmeadow/bsp`. SourceKit-LSP indexes the active checkout using
one output path per source. Cross-module navigation uses that local
index even when the binary module came from another checkout.
`collider lsp` runs the host role's SourceKit-LSP for a client that grants
workspace trust itself, such as Claude Code, whose repository plugin
`.agents/skills/bitmeadow-lsp` starts it, beside gopls for Collider's own Go
through the launcher's `--gopls`, which pins gopls's version and installs
it in its own module graph.

## Product store

Each task key addresses one OCI manifest at `ghcr.io/bitmeadowhq/products`
under `sha256-<key>`. The [signed result](../../collider/internal/product/proof.go)
binds the key to its named outputs, sorted by slot, with their media types,
sizes and SHA-256 digests. Sign the SHA-256 of that canonical manifest
before adding the Sigstore bundle annotation. Use this identity for
divergence checks. The digest reported for the published manifest
addresses the complete registry object, including the bundle.

Protected main stages only missing blobs. Concurrent stages share the
same presence check and upload per repository and job. Verify local bytes
even on a hit. The [signing queue](../../collider/internal/product/batch.go)
covers ready results in one in-toto statement within a job and repository.
The statement is SLSA build provenance, signed with an ephemeral key that
Fulcio certifies for the job's OIDC identity. Collider signs what it
publishes, and no workflow step signs.
The first signs immediately. While a bundle is in flight, collect the
next group until its predecessor finishes, 16 subjects arrive or two
seconds elapse. Check the serialized bundle against every digest before
publishing each signed result with one tag write. A failed signature
fails that batch. Tag failures belong to their individual products.

A product's proof says protected main built it under its key. Every other
fact about products is a [record](../../collider/internal/product/record.go)
beside them: a manifest under its own tag and artifact type, with at most
one detail layer and a proof of the same kind over its own canonical form.
The artifact type sets each record's signed subject apart from a product's
and from every other record's, so no proof stands in for another. An
unsigned record, one whose proof fails and one that names another subject
are no record.

- **Reproduction**, `reproduced-sha256-<key>`. When protected main repeats
  a task on another runner in another directory and every output has the
  stored digest, it [records](../../collider/internal/product/reproduction.go)
  the key and the subject of the product it matched. A record of other
  outputs is no record: the task still owes its repetition and the next
  match replaces the tag. Only the protected reproduction job writes it.
  Every plan reads it.
- **Qualification**, `qualified-<release>-<revision>`. The
  [evidence](../../collider/internal/product/qualification.go) that a
  release met its [closed requirements](ci-architecture.md#release-qualification)
  at one revision. Only `verdict` writes it, and only for a release that
  qualified. A later attempt at the same revision replaces it.
- **Inventory**, `inventory-<run>-<attempt>-<stage>`. What one attempt
  [resolved in the store](../../collider/internal/product/inventory.go)
  when it opened, when it closed, or once a sweep rebuilt it. The sweep
  workflow on protected main signs the swept stage and the verification
  workflow the others. A reader accepts each stage only from its writer.
- **Collider's tests**, `collider-tests-<system>`. Which packages of
  Collider's own tests [passed on Windows or the Mac](../../collider/internal/product/tested.go),
  each under the key of what it is built from and reads. The verdict of a
  protected push replaces it after that system ran what it
  [had to](ci-architecture.md#selecting-colliders-tests).

Records sit outside product identity. No key reads one, and none lets a
reader reuse a product its own proof does not cover.

Every reader checks the manifest digest, canonical encoding, task key
and protected workflow provenance against the public Sigstore trust root.
Immutable products published with detached proofs retain their original
manifest digest and require their own verified referrer. The artifact
type selects exactly one proof carrier. A proven tag with different
outputs fails publication. An unproven tag grants no reuse authority
and the owner may replace it.

Sigstore's published signing configuration chooses the services a proof
uses: a Fulcio certificate, an entry in the newest Rekor log version it
offers, and a timestamp from each timestamp authority it lists. A proof
needs one observed time, the Rekor v1 entry's own or an authority's
timestamp, so signing moves to Rekor v2, whose entries carry no time, when
Sigstore's configuration does, with no change to readers.

When Rekor v1 reports that an entry already exists, retrieve it by
UUID from the configured log. Give that read the same five-minute
limit as submission, subject to the caller's earlier deadline. The
Rekor transport owns up to eight retries with exponential backoff for
transient failures. Retry the read without resubmitting the statement.
A recovered entry must pass the same bundle verification as a new one.

Nothing deletes from the store. Deletion is collection by reachability.
Its roots are the products of protected-main revisions from the last 90
days, of the latest passing sweep, of published releases and of supported
rollback cohorts. Record the roots durably as immutable manifest digests,
including the hits a run reused from earlier runs: the inventory records
do so for every protected attempt and successful sweep. Follow each root to
its products, layers, qualification results and attestation referrers.
Protect publications in flight: an attempt's opened inventory names the
keys it may still publish under. Retain a protected push candidate and
its closed inventory with all referenced products until qualification
or the candidate's 14-day expiry. The longer 90-day retention of protected
products still applies. A missing or incomplete root inventory
stops deletion. The scheduled collector reports what it would delete
before its first destructive run. Read the
[inventory](collider-build-qualification.md#product-store-inventory)
before deciding whether to proceed with the
[isolated registry check and collection](product-store-collection-plan.md).

## Local storage

The account cache is shared by every checkout of the user: on macOS under
`~/Library/Caches/Bitmeadow/Collider`, on Linux under
`$XDG_CACHE_HOME/bitmeadow/collider`. Its sections hold verified downloads,
bare Git repositories, the [Linux environment's](#linux-environment) trees,
product payloads, this account's local results, and the Swift Android SDK.
Entries are content-addressed and immutable,
except a local result: it is named by its task key, names the payloads
its execution wrote, and is replaced when the key executes again. A
command installs or evicts an entry under an exclusive kernel lock on the
entry's lock file and uses it under a shared one, so reclamation never
takes an entry a command is installing or reading, the moment between its
lookup and its use included. Users that find an entry missing give up their
shared locks before one of them installs it, so they cannot deadlock, and
the entry is checked again once held alone. An install stages beside the
entry and renames it into place, so an entry appears whole, concurrent
commands never collide, and a killed installer leaves only staging that
the entry's next installer or a prune removes. An entry's lock file lasts
as long as the entry, its staging or a holder does. A prune removes it
with the entry, so the cache holds nothing for an entry it no longer has.
Whoever takes the lock confirms that the name still leads to the file it
locked, and a user that opened the file before its eviction starts over
on the entry's new one.

No product store holds a local result's payloads, so nothing can fetch
them again. A resolution that reuses a local result leases every payload
the result names when it decides, and keeps the leases until it closes:
a consumer stages a payload long after that decision. A result that names
a reclaimed payload is a miss, and the execution that follows records it
again. The results follow the same budget as the payloads they name.

After every command that
fills the cache, idle entries are reclaimed least recently used first toward
a 32 GiB budget. A Linux host's budget is 20 GiB larger. Half is the size
of the environment's trees extracted: a role installed on the host never
counted against it, and a tree every build reads is never the least
recently used, so the trees would otherwise take their room from the
products. The other half holds the Android emulator and its system image,
which every checkout's emulator lanes share. An
assembled tree's fetched files leave the downloads at once, since the tree
holds their bytes. There is no `clean`: `collider cache usage` lists the
entries, and `collider cache prune` reclaims on request, toward that budget
or a smaller `--budget`. It skips an entry in use, which a later prune
reclaims. Both run while another command builds or prunes: an entry that
goes while a listing measures it counts as gone.
`COLLIDER_CACHE` names a directory a command uses as its cache
instead, so a measurement starts from a store it controls and never clears
the account's; the machine's holds stay the account's, so an isolated
command still takes its turn on a seat. The
[build qualification](collider-build-qualification.md#measuring-a-build)
defines the trial procedure.

Each checkout keeps its own build trees under `.bitmeadow/`: SwiftPM scratch
trees in `.bitmeadow/swiftpm` for the packages SwiftPM builds (the Android host,
swift-java and the Wayland generator), extracted product trees in `.bitmeadow/trees` at
paths fixed by their digests, so incremental builds that read them stay
valid, run records in `.bitmeadow/runs`, and under `.bitmeadow/identity` the
key and canonical inputs each declared task was last satisfied under, which
is what a later miss is explained against.

A task executes in `.bitmeadow/work/<task>`, on every host and whatever else
the checkout resolves or keeps open. A compiler writes the paths it was
given into what it produces: imported module and header paths into debug
information, object names into AddressSanitizer reports. Those paths are
therefore the task's own and the same for every execution, and the
[layout](../../collider/internal/layout/layout.go) that names them is
part of [every key](#tasks-and-keys). The
directories belong to the command that holds the checkout. It empties
them when it is admitted, so nothing a killed command left stays, and
removes them when its execution ends. Once the resolution keeps a task's
outputs, only the modules the task staged for import stay in its
directory: a compiler's shared module cache names the module maps an
earlier compile of the command read there, and a later compile opens
them. A file several tasks staged from one archive is held once and linked
at each of their paths. A failed task's directory stays whole.

What a [resolution keeps](../../collider/internal/plan/work.go) until it
closes lives apart, in `.bitmeadow/outputs`: the outputs it fetched, the
outputs each executed task returned, linked out of the task's directory
once their digests are taken, and what it exchanges with the run's other
jobs. A resolution can stay open after its command's execution ends, as
`collider run` does while the application runs. Overlapping resolutions each hold the lowest numbered slot no other
holds, and a claim removes what an interrupted resolution left there. No
tool is given a path inside it. Each resolution's directory has a new
name, so a path that did reach an output would change its bytes on every
run and fail the first reproduction.

On first use of an extracted tree, the resolution acquires a shared
[checkout lease](../../collider/internal/plan/trees.go) through session
close. This includes reads after the plan returns. A reader touches the
digest directory on use. The last reader takes exclusive ownership before
removing abandoned extraction directories and reclaiming the oldest trees
toward a separate 32 GiB of allocated file blocks per checkout. A competing
reader defers reclamation. A resolution that reads no tree skips the sweep.

Framework compiles name sources relative to the checkout. Swift Testing
records those names verbatim. A C compile also names each include
directory of the checkout relative to it: an UndefinedBehaviorSanitizer
check and the name of an unnamed type carry a header's path as the
compiler was given it, which no prefix map rewrites. Swift objects keep source debug information
and omit references to local Clang module cache files, whose paths
belong to one account's cache. Each compile writes fresh objects and
disables LLVM incremental code generation so its path-dependent reuse
hash stays out of the object. A program carries its debugger module
without serialized compiler search options or editor source locations.
Build trees are never inputs: a
task's key decides whether it is current, and deleting them only costs time.

## Execution

A command resolves its selection in dependency order. The scheduler
estimates the longest remaining chain from each selected producer by
counting downstream edges. Builds waiting on other jobs count consumers
across the hosted catalog and exclude hardware lanes. Local builds count
the selected tasks. CPU slots and paced registry requests use separate
[queues](../../collider/internal/admission/queue.go). Hosted jobs prioritize the producers
that other scheduled jobs need, including their prerequisites. Within
each group prefer the longest remaining chain and resolve ties in
arrival order.
Admit the oldest eligible CPU request at least every eighth grant and
the oldest registry request at least every other start. A transfer or
verification may return to the registry queue several times. Keep one
heavy action active at a time, beside ordinary ones. A measurement's
action runs alone: once it waits, no other action of the command starts,
those already running finish, and it holds every slot until it ends, so
no compiler, linker or second measurement shares the machine with a
trial. A lane on the machine's own seat runs alone the same way, because
the display it takes over is where pacing and timing judge a change.
Its hold on the machine, below, extends that to every command of the
account, including another checkout's lanes on the virtual test seat.
Cancelling a queued
request or racing a grant releases any reservation. These decisions leave
keys and prerequisites unchanged.

Every link runs in its task's directory and names its output from there.
On macOS the [link recipe](../../collider/internal/framework/link.go)
keeps the clock and the checkout's location out of every library and
program it links, in every configuration. The linker's debug map names
each object it read and when that file changed, and the image's UUID
and signature cover the map. The recipe passes `-reproducible`, strips
the task's directory from the map with `-oso_prefix` and names a
program's Swift module from that directory. `dsymutil` reads the objects
from the same directory and records the image's path as given, so a
symbol bundle carries no location either. The
[fresh-cache comparison](../architecture/system-architecture-qualification.md#matched-cache-trials)
checks the output trees at one checkout path and the
[two-directory comparison](collider-build-qualification.md#mac-link-relocation)
at two.

Collider writes its own archives, zips and staged files with Go's
standard library, so their bytes follow their contents alone.
[Extraction](../../collider/internal/archive/tree.go) gives every entry
of an archive one modification time, which the archive's bytes choose. A
tool that copies a file's time into what it writes copies a fact of its
input and never the clock. The time changes with the archive: a compiler
that validates a cached module by the times and sizes of the headers it
read rebuilds the module when another product is extracted at the same
path and reuses it when the same one is. A constant time would hide a
header change of equal size from that cache. The extracted directory
itself keeps the time of its extraction, which orders reclamation.

Independent tasks resolve concurrently. Within a protected publishing
job, a task releases its local consumers once the planner has the output
digests, has stored any new outputs and has checked the task's evidence.
A verified hit can also release local consumers. Each task keeps its
publication obligations until all its prerequisites succeed, including
those reached through hits. The command waits for every task to settle.

A task can [hand declared outputs on](../../collider/internal/plan/pipeline.go)
before its run ends. A framework hands on its interface and binary module
once the frontend that writes them ends, while its object still compiles
and its interfaces are still checked. A consumer that declares it reads
nothing else starts then, and can read nothing else. What it makes is
provisional: it is kept, shared, published or given to a link only once
each such task has ended well. A late failure stops the consumer,
discards its work and blocks it, whatever it had met itself. A module
whose frontend also writes its object is never early, nor is a product of
another job or one a reproduction finds different.

One mechanism, [holds](../../collider/internal/hold/hold.go), arbitrates
between commands. A run holds a named resource shared or alone, through a
kernel lock that a run which dies releases. Requests pass a gate in turn, and
one that waits to be alone keeps the gate closed, so later sharers cannot
hold it off. Each request records its work and checkout: a run that waits
names what it waits behind, and `collider locks` lists them all.

- A command holds its checkout alone from the first task it executes, since
  the task's directory is the checkout's. A command that reuses everything
  never waits for it.
- A task can hold a machine resource alone, such as the test seat.
- Every action shares the machine, so commands in separate checkouts run at
  once. A measurement's action, and a lane's on the machine's own seat,
  holds it alone. An application the user runs holds none of it, since it
  lasts as long as they use it.
- A command passes the machine's gate before it reads sources and resolves
  keys, which runs git and hashes files, and lets go at once: it starts
  that work only while no run has the machine alone or waits to.

Take them in that order: checkout, task resource, slot, machine. An action
waits for nothing once it holds the machine, and a command at the gate
holds nothing, so commands never deadlock.
A program started outside Collider is not arbitrated.

A task's actions
run in owned process groups (`internal/supervise`) that bound silence and total
time and record each action's output. On Linux a build action runs in a
[root](#linux-environment): under bubblewrap with every namespace unshared,
over its environment's trees and the paths its recipe binds, and with
nothing else of the host. What runs on the host itself, a lane that needs
its devices, keeps bubblewrap's network
isolation (`--unshare-net`) and sees the host at its real paths. Such a
test run also has an empty `/tmp` of its
own, so lanes that run at once never take each other's machine-wide names
there, such as an X display's lock; a measurement lane keeps the host's, as
its references were taken. A delegated test that starts sessions receives
a short, private host directory as `TMPDIR`. A bind mount makes that
directory visible inside the sandbox at the same path so the user manager
can open application logs and working directories. The lane removes it
after the runner exits. The lane recipes select the test mounts. A
framework compiler's root binds the checkout at its own path, read-only,
and its task's directory.
The shared process implementation applies the ordered mounts and owns
network isolation. A policy change in the framework leaves Skia reusable.

No process Collider starts inherits a credential. As it starts, Collider
[takes](../../collider/cmd/collider/credentials.go) each secret its caller
hands it out of its own environment: the registry and coverage tokens, the
job's runtime and OIDC request tokens, and `GH_TOKEN` and `GITHUB_TOKEN`.
It gives each to the code that presents it. An action, a lane, a developer
tool and an application receive none, whatever environment a recipe passes.

Acquisition (`internal/acquire`) runs before, on the
host, and fetches only pinned inputs: a download checked against its SHA-256,
or a Git commit exported by hash. A download asks its origin again while
the origin fails transiently, with a lost connection, a body cut short or
a status that says to return. It waits as long as the origin asks and
fails at once when that is more than a minute. It names its client
`collider`, because an origin can limit a library's default name.
A key reads a pinned submodule by its
gitlink, so a host takes a native prebuilt as a hit without checking the
submodule out.

`--await DURATION` waits for products other jobs are building instead of
building them. In protected-main CI, every job awaits the other roles'
products on the store; in a pull request, which cannot publish, jobs exchange
products through the run's artifacts (`--share-with-run`,
`internal/runstore`). A sharing job stores each result it executed that
another job of the run reads, and each failure of one, as an artifact of
the run while the run is in progress. The plan names those tasks to each
job, and the rest stay out of the run's artifacts, of which a job may hold
only so many. An
awaiting job stages a shared payload only after checking it against the
digests its descriptor names. Sharing, publication, reproduction and
fetch-only exclude one another, so shared bytes never reach the product
store. A failure recorded by the producing job ends the wait
at the next observation. A job that never got a runner records none, so
each waiting job also asks GitHub every two minutes which jobs of the
attempt have ended, and stops waiting for a product whose job ended
without it. The plan's `producers` output, in `COLLIDER_PRODUCERS`, names
each task's job. Without an answer the wait lasts to its limit. Poll with jitter around an increasing interval
starting at five seconds and settling around twenty. The first unproven
manifest shortens the next wait to about a second. At the deadline or
when a watched producer finishes, perform a final verified lookup.
Trust failures propagate immediately.

A developer's machine does the same for the run of its own revision. When
the checkout is a clean revision of `main`, a product is missing and the
protected run of that revision is still producing it, the command names
the run. With `--wait-for-ci DURATION` it
waits for each such product instead of building it, and stops waiting
when the run finishes without one.

`--reproduce` executes again the selected tasks this host owns, hits
included, and requires every output to match the stored, verified
product. It publishes no product, refuses a host that differs from its
declared role, and leaves out measurements and, with `--await`, the tasks
its patterns did not name. With `--prove`, in a protected job, it records
each match in the [product store](#product-store). A task that writes
other bytes fails and leaves no record. The
run's directory keeps both copies of each differing output under
`differences/TASK/` as `SLOT.stored` and `SLOT.rebuilt`, and the failure
names the entries two archives disagree on. The stored product then
serves that task's consumers, so each is rebuilt from verified inputs and
judged on its own, and one run finds every task that does not reproduce.
[Hosted CI](ci-architecture.md#jobs) repeats what each push builds of a
release before publishing it, and sweeps the whole store every week.

## Hosted CI

Reuse requires the same inputs, execution obligations and trust as a
fresh result. Compare the [invalidation matrix](collider-build-qualification.md#invalidation-matrix)
against resolved keys and consumed outputs. A stale hit blocks reuse.
Measure both elapsed time and total work. Assemble the
[development runtime](collider-build-qualification.md#runtime-assembly)
beside the framework products it consumes. A hosted job runs what holds
on any machine: a measurement names the hardware it needs and
[no hosted job runs one](ci-architecture.md#jobs).

One planning job runs `collider ci jobs`, which derives every key without
building and divides the tasks that are not hits among jobs by role and build
group (`internal/cijobs`). Every task falls in exactly one job; a portable
task joins the job of its first need with a role, or the Linux role's main
job. An empty matrix starts no product jobs. Collider's own checks and
hygiene run independently. Each product job must derive the same keys
as the planner. A disagreement fails at the affected task.
[CI architecture](ci-architecture.md) defines the workflow.

## Generated sources

Committed generated sources include the Vulkan, Windows and Wayland bindings,
fixture shaders and the swift-cxx-interop skill's references. Each
generator's generated-source check fails while the committed files differ
from its tree, and `collider generate NAME` writes the tree into the
checkout: it makes the committed files under the generator's roots exactly
the tree and leaves untracked files alone. Generators are portable: they
belong to no role, and either host produces the same bytes under the same
key. One that runs the Swift toolchain uses its host's pinned one and keys
on both hosts' ([`hostswift`](../../collider/internal/hostswift/hostswift.go)).
Shader generators run on the Linux role with pinned Slang. A Mac can fetch
their trees. The compositor
comparison embeds SPIR-V in the Linux renderer tests. The GPU view
fixtures also embed WGSL and Metal source. Each generator automatically
gets a check of its committed tree. The Collider skill renders from Collider's own command tree, so it
is no task: `collider generate collider-skill` writes it, and a Go test fails
while it differs. The swift-cxx-interop skill renders from a pinned commit
of `swiftlang/swift-org-website`, and updating it moves the pin. No check
reads the network or follows an upstream branch.

## Choosing tests

A test program links what it tests, so a lane's key changes with any code
beneath it. The key says what may no longer be assumed. It does not say
what is worth running first. `collider affected` compares the checkout with
where its work left `origin/main` and
[sorts the lanes](../../collider/internal/affected/affected.go) the change
reaches:

| Group | The lane covers | `collider test --changed` |
| --- | --- | --- |
| Direct | a module whose files changed | runs it |
| Contract | a module whose own code compiled differently against a changed interface | runs it |
| Downstream | only code that stayed as it was, linked with the change | lists it, and `--downstream` runs it |
| Measures | nothing: it times code that uses a module whose files changed | lists it |

`collider test --changed` also runs the host's `sdk.release-check` when the
change reaches it. Only the Mac's display lane also builds as the SDK does,
and only that check compares the interfaces with their baselines.

A benchmark judges a change only against another measurement, so the report
names the ones whose program uses a changed module and runs none. The
amount of work an operation does is a test of the module that does it: its
suite checks the count, on any machine.

A lane that needs a GPU, a seat, a quiet machine or a sanitizer build runs
only by name, whatever its group. The report names every lane it leaves out
that has no passing record. Downstream lanes can fail, so hosted CI still
runs every lane whose key changed.

- **Nothing declares coverage.** A suite covers the modules it imports from
  its own area, the directory that holds `Sources` and `Tests`. A module
  its area has no suite for is covered by the suites that import it, or
  else by those that cover its importers.
- **The base is never built or checked out.** A key hashes a task's inputs.
  Putting back the base's sources, and what its producers wrote then, gives
  the base's key, and the account or the product store says what that key
  built. Both the interface and the objects compare by digest.
- **Importers compile before they are ruled out.** When an interface
  changes, the command compiles each importer and compares its objects. One
  that never used the changed declaration compiles to the same bytes, and
  the change stops there. One that no longer compiles fails the command.
- **Missing evidence counts as change.** An importer that nothing built at
  the base is selected and reported as such. Protected main records its
  builds, so this follows from comparing with an unpublished commit.

The sorting enters no key and no hosted job reads it. For local
`test --changed --debug`, the catalog identifies exhaustive cases within
selected lanes. The report and `affected --debug` name each omission and
the command that runs the full lane. A suite edit, missing comparison,
explicit filter or skip preserves the caller's full selection. An automatic
skip enters only its own lane's ordinary test selection key. Explicit
lanes, optimized verification and hosted jobs retain every case.

## Observation

An explicit or hosted run reports every failure its selection has.
A failed task blocks its
dependents. A local consumer already working when publication fails can
finish its recipe, but cannot publish its result. Independent tasks still
run, and each module compiles as its own task.
Local `test --changed --debug` prioritizes ready tests, stops sibling
actions on failure and cancels remaining work at the first failed task.
The failed task keeps its diagnostic and log. Its dependents are blocked,
other running work is cancelled and work still waiting on unrelated
inputs is unstarted. A completed verified result remains reusable.
Local debug products use the account cache directly after the normal
host check. Protected CI never publishes them. Release inputs, other
roles, fetch-only requests and declared-key verification retain their
product store rules.

Interruption is
not failure: the first interrupt stops the whole run, and its stopped tasks
are cancelled, never failed or blocked. It stops a recipe's own work
between actions, such as a download, and a wait for another job's
product, as it stops the actions.

Local commands show active work and elapsed time, stream distinct compiler
errors and Swift Testing issues per action, and keep the complete scrubbed
action output in the run directory. Failures with no recognized diagnostic
show the last twelve lines. The task counts and run ID identify the record.
Invoke Collider directly and use `collider report` for the critical path.

The run ends by naming each failed task with its reason and the
`collider logs` command that prints its log, then counting the blocked
tasks behind each set of failures. On Actions every failed task is an error
annotation, compiler errors are annotated at their source, and the job
summary lists each task's state with the end of every failure's log. The
run's record keeps each failed and blocked task, with what blocked it and
the failures behind that: `collider runs` lists them under each run, and
`collider logs` prints a task's log. A Linux test lane prints a
crashing test's backtrace into its log, from any thread: Dispatch's and Swift
concurrency's threads block SIGABRT, which the runtime's fatal errors raise
through abort(), so the lane's runner supplies its own abort that unblocks it
before raising. Linux code keeps frame pointers, which the backtracer unwinds.

Every run also records why and how long. A task that reuses nothing states
its cause: absent, changed, evicted, untrusted, or unavailable. `collider
plan` shows the cause with the first inputs that differ from the identity
the checkout last accepted, and `collider explain` follows a changed key
through its producers to the sources, recipe files, arguments, and tools
that changed first. The run's trace times each kind of work a task's
resolution does, from waiting for prerequisites to publication, and each
action by class; `collider report` totals it, reconstructs the critical
path, and joins several jobs' records by the products they exchanged;
`collider report --trials` reads repeated runs of one selection as samples
and prints each measure's median, range, and spread; `collider report
--lanes` shows each test lane that failed beside every other execution of
its key, so a failure and a pass under one key read as two executions of
one lane. The [diagnostic contract](ci-diagnostic-artifacts-contract.md)
defines the record. None of it enters a key: a task's `Configuration`, an action's
`Class`, and the job's name describe work and identify nothing.

## Engineering rules

- One URL and one revision own each Swift package identity across direct
  and transitive edges. Offline builds never resolve: resolution is
  acquisition.
- Work that needs the network moves that acquisition into its own pinned
  input; enabling networking or adding retries to a build is never the fix.
- A recipe writes intermediates into build trees and copies only final
  products into its declared outputs. Architecture-specific work never shares
  a build tree.

## Deliberate omissions

Collider has no remote execution, no daemon, no shared cache beyond the
attested product store, no versioned persistence format, and no generic
build abstraction. Each needs a concrete product need and its own boundary.

It reuses nothing smaller than a task: no single object of a module, no
entry of the compiler's cache and none of its incremental state.
[Local edits](collider-build-qualification.md#local-edits-and-the-compilers-own-reuse)
records what the last two did and what would reopen them. A smaller unit
needs a measured gain that outweighs its requests, transfers and storage.
