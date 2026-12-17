# Hermetic Linux builds

Status: active. Phases 1 and 2 are complete. Phase 3 is next.

## Invariant

The same Linux build inputs produce the same keys and bytes on a hosted
runner and a developer workstation. Collider supplies each build action
with exactly its declared tools, system files and dependencies. Native
execution, device qualification and external consumers still exercise
the environments where the products run.

Today the [Linux role](collider-architecture.md#roles) compares installed
packages with declared versions. The [host comparison](collider-build-qualification.md#hosts-that-differ-from-their-role)
found different packages on Ubuntu 26.10 even with matching Swift and NDK.
The [sandbox](../../collider/internal/process/command.go) isolates networking
while exposing the host filesystem. A [fresh Ubuntu 26.04](collider-build-qualification.md#fresh-linux-host)
derives every declared key and still writes other bytes, because the
toolchain's directory and the archive's architecture variant reach the
outputs under keys that name neither. Preserve the existing key
distinctions until the replacement passes the prototype gate.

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

Use a dated, signed Ubuntu 26.04 archive snapshot, which
`snapshot.ubuntu.com` serves by timestamp. Take its `amd64` packages and
never the `amd64v3` variant, which carries the same versions. Pin the
resolved dependency closure by package, architecture, version and digest.
Acquire verified upstream bytes on the host. Assemble deterministic,
independently addressed trees offline, with fixed paths, modes, links and
generated configuration: accounts, name service, locale, time zone, Git
and the font cache. Rebuild each tree from its pins without an existing
store. Keep compiler distributions upstream-built under the [toolchain policy](../architecture/nucleus-runtime-architecture.md#toolchains-and-artifacts).

Separate the base runtime, native headers and libraries, Swift and LLVM tools,
Android NDK, JDK, Android SDK, Gradle dependencies and Node. Hold one GCC
installation and the declared linkers alone. Pin the browser and Wasm
tools their recipes consume, with the shared libraries the browser loads.
Check [redistribution terms](../distribution/source-and-product-licensing.md)
before publishing any tree. Keep restricted inputs locally provisioned and
digest-verified. Only protected CI publishes eligible trees as attested
Collider products. Lease their verified extractions through the account cache.

Use a fixture to exercise the mount policy before changing production jobs.
Mount each tree at one path on every host, because compilers write a
tool's path into what they produce. Expose only the inputs a task keys,
including transitive tools, libraries and configuration. Cover loader
paths, include and link search paths, pkg-config, locale, environment
variables and cache locations. A host-only header or executable must stay
invisible. Deny network access during execution and fail clearly on a
missing input. Start the sandbox with the host's bubblewrap.

**Gate.** Build Swift Foundation, a C++ bridge, Skia and `android.project`
on the declared Linux role and on Ubuntu 26.10. Compare plans, resolved
keys, output digests and run records across independent cold roots. Repeat
with a changed checkout path, a toolchain installed elsewhere on the host,
unrelated host packages, the other architecture variant's packages and
empty caches, Gradle's included. Measure acquisition, transfer, warm reuse
and disk against Phase 2's limits. Resolve unexplained differences before
replacing the production path.

## Phase 4 — Replace the host filesystem in build actions

Make the shared bubblewrap policy the sole Linux build path. Move every
[command that finds a tool through the caller's environment](#phase-2--inventory-inputs-and-define-the-host-boundary)
to it. Migrate the Web, Wasm and Windows cross-build mounts with it. Keep
the Windows SDK read-only and local and preserve the existing opt-in task
scope. Preserve native runtime isolation, socket restrictions and hardware
requirements. Make Gradle resolve pinned dependencies during acquisition,
build offline and write to private scratch instead of the checkout.

Replace the build role's package version survey, Debian revision matching,
distribution check and installation of build dependencies with verified
inputs and explicit host capability checks: bubblewrap, its AppArmor
profile, user namespaces and the user service manager. Replace the
image-specific host package setup for builds and the workflow's Gradle
cache. Preserve setup for genuine host dependencies, the test seat and
independent SDK consumers. Build Collider with `CGO_ENABLED=0` in the
launcher. Update launcher and setup help, the generated Collider skill, CI
preparation, cache keys and diagnostics together. Remove the trial
fixture's alternative execution path at cutover.

**Gate.** Extend the [invalidation matrix](collider-build-qualification.md#invalidation-matrix)
and compare actual executions against it. Record the initial Linux key
changes separately from these subsequent edits.

| Edit | Required effect |
| --- | --- |
| Host package outside the mounted inputs | No change to hermetic tasks. |
| Node or an Android SDK component | Only recipes using that component and their affected consumers change. |
| Native header, compiler or shared runtime | Revalidate each task that can read it. Preserve unrelated tools and macOS keys. |
| Mount policy | Revalidate every recipe whose visible inputs or execution change. |
| Missing or corrupt tree | Reject the input or restore its exact verified bytes. Never substitute host files. |

## Phase 5 — Qualify clean hosts and pin updates

Run setup on a clean Ubuntu 26.04 host. Resolve the same unedited revision
on Ubuntu 26.10 by fetch alone. Explicitly fetch and verify the environment
trees as well as the [release outputs](collider-build-qualification.md#fresh-release-fetch).
Rebuild a representative task locally against fetched inputs and match its
stored digest. Run protected and contributor verification, sanitizers and
the reproduction sweep. Check native application loading, the external SDK
and [hardware qualification](hosted-ci-plan.md) separately.

Document how to refresh the signed snapshot and individual tool pins,
review the resolved dependency and license changes, and prioritize security
updates. Exercise an update, stale or damaged archive metadata, loss of a
mirror and restoration of the previous pin set. Retain inputs for supported
releases and rollback cohorts.

**Gate.** Record fresh-host results, update reach, missing capabilities,
reproduction and the final cost comparison. Repeat the store inventory
and record the decision on [collection](product-store-collection-plan.md).
Transfer the rules to [Collider](collider-architecture.md), [CI](ci-architecture.md)
and the runtime toolchain policy. Reconcile the hosted and contributor
plans, preserve repeatable checks in [build qualification](collider-build-qualification.md)
and retire this plan.
