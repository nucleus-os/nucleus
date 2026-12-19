# Hermetic macOS builds

Status: active. Phases 1 to 3 are complete and Phase 4 is next. The
[Linux environment](collider-architecture.md#linux-environment) is
complete: a recipe's declaration of what an action reads, writes and
reaches is the sole Linux build path.

## Invariant

The same macOS build inputs produce the same keys and bytes on a hosted
runner and a developer's Mac. Each build action reads the declared Xcode,
the sealed system volume and its declared inputs. It writes its own
directory and reaches no network. Native execution, Metal qualification
and external consumers still exercise the environments where the products
run.

A developer's Mac that holds the role's Xcode therefore builds nothing
that protected main already built. A first clone of an unedited revision
resolves by fetching the published products, and an edit builds only the
tasks whose inputs it changes. Homebrew, the Command Line Tools, another
Xcode beside the role's and the caller's environment change no key and no
product, so they cost no fetch. A Linux host has had this since its
[environment](collider-architecture.md#roles) replaced the host's packages
in every key.

Every macOS build action runs under the
[confinement](collider-architecture.md#macos-confinement): a Seatbelt
profile that shows the declared Xcode, the system volume and the action's
declared inputs, with a fixed environment. Collider finds that Xcode among
the host's applications and runs its programs by path, so the Xcode a host
selects and the caller's environment reach no build. Before the cutover a
Mac action ran as an ordinary process of the caller, reached the network,
read every file its user could and found its tools through `xcrun` and the
host's Xcode selection. No task runs the Metal compiler: an
application compiles its shaders through the SDK's shader plugin or at run
time, so the role needs no Metal Toolchain. When the
[shader plugin](../graphics/nucleus-gpu-plan.md) compiles Metal libraries on
macOS, the consumer check's host needs the toolchain as an application
developer's Mac does, and that work declares it for the host.

[Mac link relocation](collider-build-qualification.md#mac-link-relocation)
holds a product to the same bytes from any checkout directory on one host.
Hosted reproduction repeats tasks on runners of one image family with Xcode
at one path. The [first comparison](collider-build-qualification.md#macos-environment-baseline)
of a hosted runner with a developer's Mac matched 191 of 307 tasks. The 116
that compile objects record Xcode's directory in their debug information,
and two of them the per-user temporary directory.

## Platform constraints

macOS grants a user no mount namespace. An action cannot run in a root
assembled from trees, and no path can be given another meaning. The
confinement is a Seatbelt profile that `sandbox-exec` applies before the
action starts. Every process the action starts inherits it and none can
leave it. A profile restricts what the host's paths allow and relocates
nothing. [Linux's rule](collider-architecture.md#linux-environment)
that each tree mounts at one path becomes the rule that no host path
reaches a key or an output.

Xcode is installed under Apple's license and is never redistributed. It
stays a locally provisioned input that its version and build identify, as
the roles state. The system volume is sealed and authenticated, so
`/System`, `/usr`, `/bin` and `/sbin` hold exactly an OS build's files. What
differs between two Macs with one Xcode lives in `/usr/local`, `/opt`,
`/Library`, `/Applications` and the user's home. The profile hides all of
it.

A guest system is not the design. `apple/container` runs Linux guests,
which hold neither Xcode nor Metal. A macOS guest pins the whole system at
the price of an image per Xcode, paravirtual graphics that qualify no
Apple GPU, and a second layer of virtualization that GitHub's arm64 macOS
runners, themselves guests, do not provide.

The manual marks `sandbox-exec` deprecated and names no replacement for
confining a command. SwiftPM and the Swift compiler apply it to manifests
and plugins themselves. The host capability check runs it and fails clearly
when it is absent. Reopen the guest design if a macOS release removes it.

## Observations

These probes ran on macOS 27.3 with Xcode 27.3 (27C47), with System
Integrity Protection and the authenticated root enabled, and with Homebrew
and the Command Line Tools installed. They shape the phases below, and the
[inventory](collider-build-qualification.md#macos-environment-inventory)
of Phase 1 counts what they found.

| Probe | Result |
| --- | --- |
| A profile that denies by default and allows reading the system volume, Xcode and one scratch directory, with no network, no Mach service and a private home | `swiftc` compiled and linked a source that expands a toolchain macro. |
| A read outside the profile | `Operation not permitted` for data and metadata alike, where a Linux root reports no such file. The kernel logs each denial with the process, the operation and the resolved path, and `log show` prints them without privileges. |
| An allow rule marked for reporting | The same log names each allowed operation, by process and without its parent. It does not carry a build: 2,000 compiles reported 369,388 operations in four seconds, after which the log stored no report from any process, denials included, until the Mac restarted. No profile marks an allowance for reporting. |
| A rule that names `/tmp` | It matches nothing. Rules match resolved paths, here `/private/tmp`. |
| A sandbox applied inside the profile | Refused as `forbidden-sandbox-reinit`, an operation no rule grants, under every profile that denies or reports anything. The compiler's own plugin sandbox failed and it reported the macro's implementation missing. With `-disable-sandbox` the same source compiled. |
| Endpoint Security, through `eslogger` as root with Full Disk Access | It names each program started with its parent, arguments and environment, and each file opened, created or replaced, each existing path asked about and each service, socket and device reached. It encodes about 12,000 events a second and queues the rest without loss, 760,000 behind 320 compiles. It records nothing of its own process group. A hosted runner grants it the same. |
| Foundation's temporary and home directories | On the host the temporary directory is the per-user one under `TMPDIR`, `HOME` and `CFFIXED_USER_HOME` alike. Inside a profile that hides the per-user directories and refuses the service that names them, it is the one `TMPDIR` names. The home follows `CFFIXED_USER_HOME` and not `HOME`. Clang and the Swift driver keep their temporaries under `TMPDIR`. |
| A profile that denies by default | Every program aborts unless it may read the root directory itself. A rule on `process-exec*` confines what starts to what the profile reads. The Swift driver loads a framework that Xcode keeps beside its developer directory, so a compile reads the application. |
| The loader's variables | The system removes every `DYLD_` variable from the environment of a program it protects, which `sandbox-exec` is. A program started through it sees none unless they are set again inside the profile. |
| A launcher such as `/usr/bin/git` inside the profile | It reports the Xcode license unaccepted, and the kernel reports `xcodebuild` refused `/Library/Preferences/com.apple.dt.Xcode.plist`, which records the acceptance. Xcode's own `git`, run by path, needs nothing of the host. |
| `xcrun` inside the profile | It writes its lookup cache to the per-user temporary directory whatever `TMPDIR` names. Refused there, it reported an unaccepted Xcode license. |
| A compile without a module cache path | The compiler chose the per-user cache directory and was refused. |
| The Metal compiler | It belongs to a toolchain with a version of its own, mounted under `/var/run/com.apple.security.cryptexd/mnt/` in a directory whose name ends in a random suffix. No task runs it, and the profile leaves the mount out. |
| The compiler's default header search | Xcode's toolchain and SDK alone. A Homebrew header named by an explicit search path was refused by name. |

## Phase 1 — Inventory inputs and define the host boundary

Complete. Endpoint Security recorded the macOS selection as it rebuilt
from an empty account cache, on a hosted runner and on a developer's Mac.
The runner holds four Xcodes and selects another than the role's. The Mac
holds one. Both hold Homebrew and the Command Line Tools. A second
recording of one task of each recipe added the paths a tool asks about
without opening them. Every file, program, service and device an action
reached has one owner: the system volume, the selected Xcode, the Metal
Toolchain, a declared input, the action's own directory, or the host. Each
thing the host owns has the decision that the later phases implement.

No host path reaches a key. Two reach an output: Xcode's directory and the
per-user temporary directory. An action needs no network, no Mach service
and nothing of the caller's home or environment to compile, link or
package. What an action took from the host then came through `xcrun`,
the shims, `xcodebuild`, SwiftPM and Foundation's temporary directory.

Every operation has a class, keeping the [Linux classes](collider-architecture.md#operation-classes).

| Operation | Owner and inputs |
| --- | --- |
| Bootstrap and acquisition | The host. The launcher, the pinned Go, Git, downloads and the Xcode survey. |
| Compilation, linking, packaging and isolated tests | Offline actions under the profile with the selected Xcode, declared sources and products, private scratch and explicit outputs. Sixteen of the hosted selection's 17 lanes are isolated. |
| Metal and window server tests | Native host for the GPU and the window server. Bind results to the tested digests and host facts. `SkiaGraphiteTests` joins the three lanes that need an Apple GPU family. |
| Applications and external consumers | Keep `collider run`, `collider lsp` and stock SwiftPM consumer qualification on the host. |

**Gate evidence.** The [inventory](collider-build-qualification.md#macos-environment-inventory)
records the procedure, both hosts' totals by owner, each host-owned read
with its decision and each lane's class. The Mac recorded 3,525,312
operations of 15,744 programs and the runner 3,614,479 of 14,897, and all
303 tasks reproduced under the runner's recording. The
[baseline](collider-build-qualification.md#macos-environment-baseline)
records the limits: the cold selection rebuilt in 18 m 49 s on a hosted
runner and 2 m 37 s on the Mac, the Mac's warm selection in 6.3 to 6.7 s,
and a start there in 2.0 ms alone and 8.3 to 8.5 ms behind `sandbox-exec`.
No hosted job measured a warm selection or a start.

## Phase 2 — Prototype the confinement

Complete. The prototype ran the framework, Skia, Skia SDK, documentation
and lane recipes under a profile when `COLLIDER_CONFINED` was set, under
keys of its own, so its products stayed apart from the role's. The release
check, the compatibility check, the public surface, Vulkan generation, the
CEF check and reload kept the host until Phase 3, which removed the
variable.

Collider writes the profile from the declaration an action already makes
for [Linux](collider-architecture.md#linux-environment): what it reads,
what it writes and whether it reaches the network. Linux realizes the
declaration with mounts and macOS with a profile. A recipe differs between
the roles only where a path cannot be remapped: a macOS root layers no
trees, shows a path only where the host holds it and reaches no network,
and a command whose root asks otherwise fails to start. The profile's text
is part of the recipe, so changing it changes keys.

The profile denies by default and names resolved paths.

- **Reads.** The system volume without `/usr/local`, the application that
  holds the selected developer directory, declared sources, consumed
  products and the action's own directory, with the metadata of each
  directory above them. No other Xcode, no Command Line Tools, no Metal
  Toolchain, no `/Library/Developer`, no home.
- **Programs.** What the action reads and nothing else: a tool only the
  host holds does not start.
- **Writes.** The action's own directory, and the Swift module cache a
  compile leases.
- **Reach.** No network and no Mach service. An action that needs a service
  names it with the reason. No action of the selection names one.
- **Environment.** A fixed set: a private home and temporary directory in
  the action's directory, the system `PATH`, and the developer directory
  and SDK stated explicitly. `HOME` and `CFFIXED_USER_HOME` both name the
  home, `TZ` is UTC and `GIT_CEILING_DIRECTORIES` names the action's
  directory. Nothing passes from the caller. A lane's library paths are
  set again inside the profile, where the system does not remove them.

Collider resolves the developer directory, the SDK and each tool's path
once, outside the profile. An action runs those paths. No recipe runs
`xcrun`, a shim that resolves a developer tool, or `xcodebuild`, and none
reads the host's Xcode selection. A build that starts a developer tool by
name alone finds Xcode's own first, because Xcode's program directories
lead the action's `PATH`: Skia's build finds `libtool` and `python3` that
way and receives its compilers and the SDK by path, and SwiftPM finds
`git`. Git reads its configuration and starts its helpers beside the path
it was started by, so it runs from Xcode's directory and never through a
link elsewhere. Collider writes the
Skia XCFramework itself, in the bytes `xcodebuild` writes. The SDK goes by
the name that carries its version, as Xcode's own builds name it. Compiles
pass `-disable-sandbox` and SwiftPM `--disable-sandbox`, because a plugin
or a manifest already runs inside the action's profile and a second
sandbox cannot be applied there.

The Swift module cache stays the account's, leased as on Linux and named
where the host holds it, because a profile cannot show it at another path.
Its path reaches no output. Every other cache a tool keeps has a path in
the action's directory.

The prototype answered what the
[inventory](collider-build-qualification.md#macos-environment-inventory)
left open.

- **Foundation's temporary directory.** Inside the profile it is the one
  `TMPDIR` names, because the profile hides the per-user directories and
  refuses the service that names them. `docc` stages its archives in the
  action's directory.
- **SwiftPM.** It runs under the profile once it finds Xcode's `git`, so
  the documentation keeps its symbol build and its site is the production
  path's bytes. SwiftPM still starts `xcrun`, whose `xcodebuild` is
  refused the host's Xcode preferences, and the build proceeds without
  their answer. The release check runs SwiftPM too and moved in Phase 3.
  The consumer check stays on the host.
- **Host paths in outputs.** A prefix map writes the developer directory
  as `/Applications/Xcode.app/Contents/Developer` wherever the host keeps
  Xcode. The checkout's map reaches the path of a nested macro expansion,
  because the action's temporary directory lies in the checkout: the
  expansion records `./.nucleus/work/TASK/tmp`, and no temporary directory
  needs a name derived from a key.

The OS build stays out of keys. Products come from Xcode's tools and SDK,
and the system supplies only what those tools load. A system program whose
output reaches a product moves to Collider's own code or a pinned tool. The
reproduction sweep across runner image updates holds that claim afterwards.

A denied read fails the action. Each command's profile carries a token of
its own. After a failure Collider reads the kernel's denials that carry it
and prints each operation and path with the program that asked.

The cutover changes two things in every macOS product beyond its key. An
image the Swift driver links records the SDK's version where it recorded
the deployment target, because the fixed environment names the SDK. An
object names Xcode at `/Applications/Xcode.app` on every host, which a
hosted runner's objects did not before it.

**Gate evidence.** The [prototype's qualification](collider-build-qualification.md#macos-confinement)
records the runs of 2026-12-18. The hosted macOS selection without the
release, 302 tasks, built under the profile on a hosted runner and on the
Mac Studio, twice on each from empty caches: every framework, bridge and
lane, the Skia prebuilt, the SDK slice and the documentation. The four
builds agree in all 302 keys and all 647 output digests. Between them
Xcode's path, the user, the system version, the checkout's path, the
Xcode the host selects, Homebrew, the Command Line Tools and a caller's
`SDKROOT`, `TOOLCHAINS`, `CPATH`, `LIBRARY_PATH` and `TMPDIR` changed. A
header and a library that only Homebrew holds fail the compile and the
link that name them, and Collider prints the refused path. The first
hosted run failed the documentation where Xcode is not at
`/Applications/Xcode.app`: Git, started through a link, read the
configuration of the Xcode its build names. Xcode's program directories
now lead an action's `PATH`. Against the production path on the Mac Studio
110 of 647 outputs differ, each by the fixed environment's SDK version,
a dependency's digest or a nested macro expansion's path. A cold selection
took 2 m 31 s under the profile against 2 m 33 s on the Mac Studio, and a
program's start 9.3 ms against 2.1 to 2.4 ms. Hosted runners differ from
each other more than the paths do: one confined cold selection took 25
minutes and the next runner's 15.

## Phase 3 — Confine every macOS build action

Complete. The [confinement](collider-architecture.md#macos-confinement) is
the sole macOS build path, as the declaration is on
[Linux](collider-architecture.md#linux-environment). Collider finds the
Xcode the role declares among the host's applications by its version and
build, and every recipe runs that Xcode's programs by path under the
profile: the release check, the compatibility check, the public surface,
Vulkan generation, the CEF check and reload joined the recipes the
prototype confined. No recipe chooses its isolation by role, none runs
`xcrun`, and `COLLIDER_CONFINED`, its key fact and each unconfined branch
are gone. The Skia prebuilt's key names the compilers and the SDK its
build receives, with Xcode at the path the prefix map writes. The lanes
stay as the prototype classified them.

The role's survey holds the facts the keys use and the capabilities the
confinement needs: Xcode's version and build, `sandbox-exec`, the
authenticated root and `/bin/bash` as the shell `/var/select/sh` names. A
host with the authenticated root off builds under keys of its own, and
publication and reproduction refuse it. System Integrity Protection is no
requirement: hosted runners run without it, and the authenticated root is
what holds the system volume to its build. The consumer check stays on the
host, requires it to select the role's Xcode and refuses another, and the
[Xcode selection step](../../.github/actions/select-xcode/action.yml)
switches a runner to it. `collider toolchain` and `collider lsp` run the
role's Xcode too.

**Gate evidence.** The [invalidation matrix](collider-build-qualification.md#invalidation-matrix)
holds the macOS rows, and the [confinement's qualification](collider-build-qualification.md#macos-confinement)
records the runs of 2026-12-18.

| Edit | Observed |
| --- | --- |
| Homebrew and the Command Line Tools moved away | No key and no output byte changed on a hosted runner. A source naming a Homebrew header fails and prints the refused path. |
| A second Xcode installed, or selected for the host | The runner held four Xcodes and selected two others in turn: every key and byte matched the Mac Studio's, which holds one. The consumer check refused the other selection. |
| A variable in the caller's environment | `DEVELOPER_DIR`, `SDKROOT`, `TOOLCHAINS`, `CPATH`, `LIBRARY_PATH` and `TMPDIR` changed no key and no byte on either host. |
| The Metal Toolchain | No profile shows it, and no macOS key names it: `TestCatalogKeys` holds every macOS key to the declared system and Xcode. |
| Xcode's version or build | `TestCatalogKeys` and the [declaration's record](collider-build-qualification.md#hosts-that-differ-from-their-role) hold the reach. An update itself waits for the next release, as an [open check](collider-build-qualification.md#open). |
| The profile | The cutover changed every recipe, and every macOS key with it, once. All 647 outputs of the selection kept the prototype's bytes. |
| A missing declared input | The action fails and names the path, which the `internal/macroot` and `internal/process` tests hold on a Mac. |

## Phase 4 — Qualify clean hosts and Xcode updates

Run setup on a clean hosted runner and on a developer's Mac whose Xcode
matches the role. Resolve the same unedited revision on both by fetch
alone, from a first clone with an empty account cache: no task executes
except those keyed on the host itself. Record the tasks fetched, the bytes
transferred and the elapsed time beside the cold build they replace. Edit
one framework source and require that only its task and the tasks that
consume it execute. Rebuild a representative task locally and match its
stored digest.
Run protected and contributor verification, the sanitizers and the
reproduction sweep. Check native application loading, the external SDK and
[hardware qualification](hosted-ci-plan.md) separately.

Document how to move the role to another Xcode, and what a system update
requires. The update itself is exercised with the next Xcode release that
hosted runners hold, as an [open check](collider-build-qualification.md#open),
and does not gate this phase. A Mac without the role's Xcode still builds
under [keys of its own](collider-build-qualification.md#hosts-that-differ-from-their-role).

**Gate.** Record the two-host results, update reach, missing capabilities,
reproduction and the cost comparison. Transfer the rules to
[Collider](collider-architecture.md), [CI](ci-architecture.md) and the
[toolchain policy](../architecture/nucleus-runtime-architecture.md#toolchains-and-artifacts).
Preserve repeatable checks in [build qualification](collider-build-qualification.md)
and retire this plan.
