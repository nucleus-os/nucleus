# Hermetic Linux builds

Status: active. Phases 1 to 4 are complete. Phase 5 is next.

## Invariant

The same Linux build inputs produce the same keys and bytes on a hosted
runner and a developer workstation. Collider supplies each build action
with exactly its declared tools, system files and dependencies. Native
execution, device qualification and external consumers still exercise
the environments where the products run.

Before Phase 4 the Linux role compared installed packages with declared
versions. The [host comparison](collider-build-qualification.md#hosts-that-differ-from-their-role)
found different packages on Ubuntu 26.10 even with matching Swift and NDK.
The sandbox isolated networking while exposing the host filesystem. A
[fresh Ubuntu 26.04](collider-build-qualification.md#fresh-linux-host)
derived every declared key and still wrote other bytes, because the
toolchain's directory and the archive's architecture variant reached the
outputs under keys that named neither. The [Linux environment](collider-architecture.md#linux-environment)
now supplies every build action, and Phase 5 qualifies it on clean hosts.

## Phase 1 — Qualify the shared account cache

Complete. The account cache holds under acquisition, concurrent readers,
zero-budget pruning and installer death together. The permanent
[process test](../../collider/cmd/collider/cache_test.go) covers them with
local inputs, and the [shared cache trial](collider-build-qualification.md#shared-account-cache-contention)
covers real builds against a dedicated trial cache. Both found defects
that are fixed: prunes that overlap, lock files and result indexes that
were never reclaimed, and a reused local result whose payload a prune
took before its consumer read it.

**Gate.** At `21eac194` the uncached Go race suite passed on Linux and
macOS. Two Linux worktrees recovered from an installer killed mid-write,
resolved the baseline's eleven keys and nineteen output digests, and a
zero-budget prune after the last lease left no file. Build qualification
records both results. All 1,222 keys the hosted plan resolved before the
change are unchanged after it.

## Phase 2 — Inventory inputs and define the host boundary

Complete. A base Ubuntu 26.04 followed the fresh-clone path and reproduced
the hosted Linux selection under a tracer that names each program started
and each file read. [Build qualification](collider-build-qualification.md#fresh-linux-host)
holds the procedure and the result. Every operation falls in one of four
classes, which the later phases keep.

| Operation | Owner and inputs |
| --- | --- |
| Bootstrap and acquisition | The host. The launcher starts `bash`, `awk`, `git`, `curl`, `shasum` and `tar` and reads the CA certificates. It downloads the pinned Go and builds Collider, which starts `git`, `bwrap` and `systemd-run`, downloads, and verifies archives and attestations itself. |
| Compilation, packaging and isolated tests | Offline actions with read-only verified tools, declared sources and products, private writable scratch and explicit outputs. |
| Device and session tests | Native host for the render node, seat, udev, delegated services and actual drivers. Bind results to the tested digests and host facts. |
| Applications and external consumers | Keep `collider run` and stock SwiftPM consumer qualification on the host. Check that installed products work without Collider's tool directories. |

Bubblewrap stays a host tool. Ubuntu grants unprivileged user namespaces
to `/usr/bin/bwrap` by an AppArmor profile that names the path, and a copy
of that binary elsewhere cannot configure its namespace. The host
capability check names bubblewrap, the profile and the kernel's namespaces.

The traced reproduction read 2,192 files from 260 of the 634 packages
installed. Of the role's 45 declared packages it read 42: no hosted task
reads `ffmpeg` or `kitty`, and `libfontconfig1-dev` only depends on the
package that holds its files. Compilers and linkers read
`libstdc++-15-dev`, `libc6-dev`, `libclang-common-21-dev` and
`linux-libc-dev` most. Tests read fonts and the fontconfig cache,
`xkb-data` and Mesa's software Vulkan driver, and start `dbus-daemon`,
`at-spi2-registryd`, `Xwayland`, `xkbcomp` and `busctl`.

These inputs reach an output or a result under a key that does not name
them. The environment fixes each.

| Input | Today | Fixed by |
| --- | --- | --- |
| The toolchain's directory | Written into every object's line table. A release identifies the toolchain wherever it is installed. | One path for each tree on every host, in Phase 3's mount policy. |
| Ubuntu's architecture variant | The hosted image installs `amd64v3` packages under the `amd64` versions the role declares, and their start files mark each executable as needing x86-64-v3. | Phase 3 pins `amd64`, the archive's default, so an executable needs what its own compile flags name. A higher floor is a separate decision that changes the flags and the variant together. |
| The GCC installation | Clang takes the newest under `/usr/lib/gcc`, of two on the 26.10 workstation. | The tree holds one. |
| The linker | The Swift toolchain's `clang` links with `ld.gold` where it is installed, as on the 26.10 workstation, and with `ld` where it is not. | The tree holds the declared linkers alone. |
| ICU's headers | Fixed: Skia's consumers [compile against Skia's ICU](collider-build-qualification.md#fresh-linux-host). | |
| The JDK, the Android platform and build tools, Gradle and its dependencies | Found through `JAVA_HOME`, `ANDROID_HOME` and `GRADLE_USER_HOME`. Gradle downloads its distribution and dependencies during `android.project` unless its home holds them, as a workflow cache arranges on hosted runners, and writes beneath the checkout. | Trees in Phase 3. Phase 4 resolves Gradle's inputs during acquisition, builds offline and writes to private scratch. |
| Node | The first `node` on the caller's path, which a fresh host lacks and setup does not name. | A tree in Phase 3. |
| The browser's shared libraries | The pinned `chrome-headless-shell` loads the host's. | Pinned with the browser in Phase 3. |
| Python and its packages | Meson runs under the host's `python3` with every installed package importable. | The tree's interpreter. |
| Accounts, name service, locale, time zone and Git configuration | Read from `/etc` and the caller's home by compilers, SwiftPM, Git and tests. | Generated configuration in Phase 3. |
| A C compiler on the caller's path | Go then builds Collider with cgo, and without one builds pure Go. Collider imports no C. | Phase 4's launcher sets `CGO_ENABLED=0`. |

Outside `internal/process`, these commands find a tool through the
environment Collider was started in. The Skia prebuilt [failed its reproduction](collider-build-qualification.md#linux-compiler-reproduction)
over one and now searches the system's directories alone. Phase 4 moves
each to the shared policy.

| Command | Tool and how it is found |
| --- | --- |
| The Linux role | `swift` on the caller's path, whose directory supplies `swiftc`, `clang` and `sourcekit-lsp`. The Wayland generator and the consumer fixture look `swift` up the same way. |
| Framework compiles | `pkg-config` by bare name, resolved outside the sandbox. |
| The CEF consumer link | `clang-21` and `llvm-strip-21` by bare name. |
| The Skia SDK bridges | `clang++-21` and `llvm-ar-21` by bare name. |
| `vulkan.generate` | Its generator under Collider's whole environment. |
| The Android tasks | The NDK through `ANDROID_NDK_LATEST_HOME`, `ANDROID_HOME` or `ANDROID_SDK_ROOT`. Gradle runs without isolation. |
| The Wasm and browser tools | `node` on the caller's path. |
| The package survey | `dpkg-query`, which Phase 4 replaces with verified inputs. |
| The Web, Wasm and Windows cross-builds | Their own sandboxes, each binding the host's `/usr` read-only. |

The Linux role hosts 1,354 tasks. 1,249 build: 1,182 framework tasks,
34 Wasm, nine SDK, five Wayland, four Android, four package sources, two
each of Skia, Vulkan and the C++ interoperability generator, and CEF,
Slang, the Tracy receivers and the runtime and shell images. All become
offline actions in the environment. So do the 68 suite lanes but one, the
18 sanitizer lanes, the three libwayland lanes, the generator lane and the
ten browser checks. `test.gpu-loader` needs the Vulkan loader alone.
Collider confines every lane's loader to the host's GPU where it has one,
so `test.gpu-headless` and the suites that render use the host's driver
there and Mesa's software driver from the environment elsewhere.
`test.LinuxSessionTests` needs the host's user service manager, which
starts its delegated service through `systemd-run`, and the three
benchmarks measure the host.

The local exceptions stay on the host: `test.session-kms`, `test.gpu-drm`,
`benchmark.shm` and `test.session-seat` on Linux, the three
`test.apple-gpu` lanes on macOS, `collider run`, `collider lsp` and
`collider --gopls`. The Windows Dispatch products and the `web.*` tasks
build only when named and migrate with their mounts in Phase 4.

The prototype is accepted against the [baseline](collider-build-qualification.md#linux-environment-baseline)
within these limits.

| Measure | Limit |
| --- | --- |
| Keys and output digests | Equal on the declared role and on Ubuntu 26.10. |
| Cold build of the trial selection | Within a tenth of the cold wall measured beside it on the same host, 9.3 s on the workstation. |
| Warm build | No action runs and no tree is hashed again: within a second of the 1.1 s measured. |
| Sandbox start | 10 ms, against 4.4 to 4.7 ms today. |
| First acquisition without Android | The 1,616 MB the role's packages and the toolchain download today. |
| Hosted restoration for a job | The role cache's 1,189,452,898 bytes and 74 seconds. |
| Extracted trees | The 10.2 GB a host holds for the role today. |
| Budgets | The account budget rises by the trees' extracted size, which a host's own installation never counted. A checkout holds no copy of a tree. |

**Gate.** Every hosted task and local exception above has a class. The
tools that start before any environment are the launcher's six, the
pinned Go, Collider, `git`, `bwrap` and `systemd-run`. A base image with
`git`, `curl`, Perl and CA certificates added built Collider with no C
compiler, installed the role and derived the declared key of all 1,354
tasks, using no product built inside an environment.

## Phase 3 — Prototype reproducible tool and system inputs

Complete. The prototype pins fourteen trees and runs the Linux framework
builds, both Skia prebuilts, the isolated test lanes and the Android chain
in roots made of them. It changes those recipes themselves and every Linux
key with them, so it lands with Phase 4. [Build qualification](collider-build-qualification.md#linux-environment-prototype)
holds the procedure and the measures.

Nine trees hold the `amd64` packages of a dated, signed Ubuntu 26.04
snapshot, which `snapshot.ubuntu.com` serves by timestamp, and never the
`amd64v3` variant that carries the same versions. Each pins its resolved
dependency closure by package, version and digest: the runtime, the
compiler's system files with one GCC installation and one linker, the
native headers and libraries, LLVM, the build tools, the test services and
software drivers, the JDK, Node, and the libraries and fonts the pinned
headless browser loads. A tree names the trees it lies over and holds
generated accounts, name service and time zone. Five more are upstream's
own builds, pinned by address and digest under the [toolchain policy](../architecture/nucleus-runtime-architecture.md#toolchains-and-artifacts):
the Swift toolchain, the Android NDK, an Android SDK of the pinned
platform and build tools with the descriptions its installer writes,
Gradle, and a Maven repository of the 557 artifacts Gradle's verification
metadata pins. Assembly reads no host tool and rebuilds each tree from its
pins without a store.

An action's root layers its environment's package trees as `/usr` and
`/etc` and mounts each upstream tree at one path, because compilers write
a tool's path into what they produce. It holds the checkout read-only, the
task's own writable directory and an empty home, and nothing else of the
host. It has one account and one host name. A build action has no network,
and an acquisition action shares the host's and nothing more. A compiler that
maps path prefixes reads the checkout where it is. Gradle and the
SwiftJava build cannot, and read it at one fixed path. The host supplies
bubblewrap alone. A fixture holds the policy: a host-only header stays
invisible, a tree and the sources refuse writes, only the loopback
interface exists, and a root that lacks a tree starts nothing and names
it.

The roots exposed inputs no key named. The SwiftJava tools link static
Foundation against the host's libxml2. Skia ran the host's Python, and its
Android build the host's `cc`. The toolchain's programs load shared
libraries that no role package declares. Gradle refuses a project directory it
cannot write, so it builds a copy of the project's keyed sources, and it
finds an SDK component only through its installer's description.

No tree is published. The Android NDK, platform and build tools are under
the Android SDK licence, whose clause 3.4 forbids redistributing them, and
the headless browser is Chrome under Google's terms. The package trees
hold Ubuntu's binaries, among them copyleft programs whose licences attach
source duties to every copy, and the Maven repository holds 320 components
whose terms are unreviewed. [Source and product licensing](../distribution/source-and-product-licensing.md#build-inputs)
records the rule. Phase 4 provisions every tree on the host that reads it.

**Gate.** Passed on 2026-12-17. Swift Foundation's test lane, the Skia
Graphite bridge, the text backend, both Skia prebuilts and
`android.project` produced equal keys and output digests in two cold
roots, a cold account and a second checkout path on the Ubuntu 26.10
workstation, whose toolchain sits under the account's home among 3,441
packages. The declared role produced the same 40 keys and digests in an
Ubuntu 26.04 container that built every tree and both Skia prebuilts from
acquired bytes alone, as another account with no Swift toolchain on its
path. A container holding the `amd64v3` packages built the selection to
the same digests. Every build started Gradle from an empty home.

Sandbox start, first acquisition, extracted size and the checkout's size
meet Phase 2's limits. Two measures exceed them, each for a stated cause.
A warm build took 1.5 to 1.8 s three times and 3.2 s once, all of it
product lookups, a third of them for trees: Phase 4's declared digests
remove those. A cold build took 32 s against 9.3 s because
`android.project` took 30 s against 8 s. The baseline's Gradle reused a
home and a task cache that no key names. The action keeps its empty home,
and a hosted runner already takes 70 to 100 s over it. Hosted restoration
is unmeasured until a hosted job reads the trees in Phase 4.

Two costs carry into Phase 4. A host holds each tree twice, as an archive
and extracted. The snapshot service answered two of three sampled
requests with `503` and took up to ten seconds over each, so 72 packages
took four minutes.

## Phase 4 — Replace the host filesystem in build actions

Complete. The [root](collider-architecture.md#linux-environment) is the
only Linux build path. Every action the role builds, generates, checks or
tests with runs in one, and no command finds a tool through the caller's
environment. The Web and Wasm cross-builds and their browser checks moved
with it: Emscripten's tools run under the Node tree, the pinned browser
loads the browser tree, and the browser's Swift runtime configures against
a tree of LLVM's development files. The Windows Dispatch products
configure and compile in the same roots with the Microsoft SDK bound
read-only, and keep their opt-in scope. Sixteen trees serve all of it.

No Linux key names a fact of its host. The distribution, Swift and NDK
facts are gone, and with them the package survey, Debian revision matching
for builds and the toolchain installer. The role declares 23 host packages
for the six tasks that start programs on the host itself: the three
device lanes, the suite that starts sessions, the SDK consumer check and
the Wayland benchmarks. Setup
checks bubblewrap, its AppArmor profile, user namespaces and the user
service manager, and the first Linux task a command executes checks the
first three again. A lane on the host, the language server, `collider run`
and `collider toolchain` take the Swift toolchain from its tree, so no
host installs one. The launcher builds Collider without cgo.

No tree is published. The lock declares each tree's digest beside its
pins, `collider environment pin` writes it, and every role reads it there,
so a Mac derives a Linux key without the tree's bytes and no run looks a
tree up in the product store. A host assembles a tree from its pins when a
task first reads it, several packages at a time from the archive's current
pool before the snapshot, refuses one whose bytes differ from the lock,
and keeps it extracted alone: the files it was assembled from leave the
account once the tree is sealed. `collider environment verify` assembles
trees in scratch and compares them and the account's copies with the lock.
The account budget is 10 GiB larger on Linux for the 9.5 GiB the trees
extract to.

A hosted job restores two caches in place of the role's packages, the
toolchain and Gradle's home: the 3.2 GB of files the trees are assembled
from, under the lock's digest, and the role's host packages. The prepare
job fills the first with `collider environment verify`.

The roots exposed more inputs no key named. Skia's Web build probed the
host's `gcc`, and the browser's Swift runtime read the host's libedit. An
isolated test loaded the host's copies of the libraries its program links:
its root now layers the native tree, so it loads the ones it was linked
against. The Wayland benchmarks load the host's libinput, libseat and XCB
libraries, which a hosted runner held only because the old role installed
every development package, and the role now declares them. The suite that
starts sessions runs on the host, and its supervisor reads the AT-SPI
configuration of `at-spi2-core`, which the first hosted run lacked: the
role declares it again and the lane names it beside the bus daemon. No
host here holds a Windows SDK, so the Windows Dispatch products are
compiled for their keys and not built.

**Gate.** Passed on 2026-12-17. The [invalidation matrix](collider-build-qualification.md#invalidation-matrix)
holds each edit on its fixture product and on the real catalog, and
[build qualification](collider-build-qualification.md#linux-environment-replacement)
holds the executions compared with it.

| Edit | Result |
| --- | --- |
| Host package outside the mounted inputs | No key of a task in a root changes. Five tasks name a host package and none of them layers a tree. |
| Node or an Android SDK component | No framework, test or sanitizer key changes. `android.project` alone reads the JDK, the Android SDK, Gradle and the Maven repository, four tasks read the NDK, the ten browser checks read the browser tree and no hosted task reads Node. |
| Native header, compiler or shared runtime | Every Linux key changes and no macOS key. |
| Mount policy | Every key of a recipe that builds a root changes, its macOS tasks included: a recipe has one identity on both roles. |
| A tree's pins | The Swift tree's digest changes every Linux key and no macOS key, and the test tree's changes the lanes alone. Both roles read the digest from the lock. |
| Missing or corrupt tree, or one whose bytes differ from the lock | A missing tree is assembled from its pins. An assembly that differs from the lock is refused and not kept. Verification discards an account's copy that no longer holds its bytes. A root that lacks a tree starts nothing and names it. |

The initial change is apart from these edits: landing the environment
rekeys every task of both roles once, a Linux task because its recipe and
its tool facts changed and a macOS task because it shares those recipes.
The hosted plan selects all 1,652 tasks, 303 of them macOS.

Hosted restoration, a hosted job's Gradle build and a runner's free disk
are unmeasured until a hosted run reads the trees. Phase 5 records them
with the cost comparison.

## Phase 5 — Qualify clean hosts and pin updates

Run setup on a clean Ubuntu 26.04 host. Resolve the same unedited revision
on Ubuntu 26.10 by fetch alone. Assemble the environment trees from their
pins there, match the lock's digests, and fetch and verify the [release outputs](collider-build-qualification.md#fresh-release-fetch).
Rebuild a representative task locally against fetched inputs and match its
stored digest. Run protected and contributor verification, sanitizers and
the reproduction sweep. Check native application loading, the external SDK
and [hardware qualification](hosted-ci-plan.md) separately.

Document how to refresh the signed snapshot, individual tool pins and
Gradle's verification metadata, review the resolved dependency and license
changes, and prioritize security updates. Exercise an update, stale or
damaged archive metadata, loss of a mirror and restoration of the previous
pin set. No store retains a pin set's inputs: a pin set assembles while
its origins serve its pins, which CI's preparation checks whenever the
lock changes, and restoring the previous one is a revert of the lock.

**Gate.** Record fresh-host results, update reach, missing capabilities,
reproduction and the final cost comparison, with a hosted job's
restoration and its Gradle build beside today's. Repeat the store inventory
and record the decision on [collection](product-store-collection-plan.md).
[Collider](collider-architecture.md#linux-environment), [CI](ci-architecture.md)
and the runtime toolchain policy describe the environment since Phase 4:
transfer what this phase adds to them. Reconcile the hosted and contributor
plans, preserve repeatable checks in [build qualification](collider-build-qualification.md)
and retire this plan.
