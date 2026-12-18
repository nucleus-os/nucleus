# Hermetic macOS builds

Status: active. Phase 1 is complete and Phase 2 is next. The
[Linux environment](collider-architecture.md#linux-environment) is
complete: a recipe's declaration of what an action reads, writes and
reaches is the sole Linux build path.

## Invariant

The same macOS build inputs produce the same keys and bytes on a hosted
runner and a developer's Mac. Each build action reads the selected Xcode,
the sealed system volume and its declared inputs. It writes its own
directory and reaches no network. Native execution, Metal qualification
and external consumers still exercise the environments where the products
run.

A developer's Mac that selects the role's Xcode therefore builds nothing
that protected main already built. A first clone of an unedited revision
resolves by fetching the published products, and an edit builds only the
tasks whose inputs it changes. Homebrew, the Command Line Tools, another
Xcode beside the role's and the caller's environment change no key and no
product, so they cost no fetch. A Linux host has had this since its
[environment](collider-architecture.md#roles) replaced the host's packages
in every key.

Today the [macOS role](collider-architecture.md#roles) compares the selected
Xcode's version and build with its declaration, and a Mac action runs as an
ordinary process of the caller. The [sandbox](../../collider/internal/process/command.go)
is bubblewrap, and recipes ask for it on the Linux role alone. A Mac action
reaches the network and reads every file its user can. Framework actions
receive the user's home and temporary directory and find their tools
through `xcrun` and the host's Xcode selection. The [Skia SDK](../../collider/internal/skiasdk/task.go)
and [Vulkan generation](../../collider/internal/vulkan/task.go) recipes pass
the caller's whole environment, less the [credentials](collider-architecture.md#execution)
Collider withholds from every process. No task runs the Metal compiler: an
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
| Foundation's temporary and home directories | The temporary directory is the per-user one under `TMPDIR`, `HOME` and `CFFIXED_USER_HOME` alike. The home follows `CFFIXED_USER_HOME` and not `HOME`. Clang and the Swift driver keep their temporaries under `TMPDIR`. |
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
package. What an action takes from the host today comes through `xcrun`,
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

Generate the profile from the declaration an action already makes for
[Linux](collider-architecture.md#linux-environment):
what it reads, what it writes and whether it reaches the network. Linux
realizes the declaration with mounts and macOS with a profile. A recipe
differs between the roles only where a path cannot be remapped. The
profile's text is part of the recipe, so changing it changes keys.

The profile denies by default and names resolved paths.

- **Reads.** The system volume without `/usr/local`, the selected developer
  directory, declared sources, consumed products, the tools Collider pins
  and the action's own directory. No other Xcode, no Command Line Tools, no
  Metal Toolchain, no `/Library/Developer`, no home.
- **Writes.** The action's own directory.
- **Reach.** No network and no Mach service. An action that needs a service
  names it with the reason.
- **Environment.** A fixed set: a private home and temporary directory in
  the action's directory, the system `PATH`, and the developer directory
  and SDK stated explicitly. `HOME` and `CFFIXED_USER_HOME` both name the
  home, `TZ` is UTC and `GIT_CEILING_DIRECTORIES` names the action's
  directory. Nothing passes from the caller.

Collider resolves the developer directory, the SDK and each tool's path
once, outside the profile. An action runs those paths. No action runs
`xcrun`, a shim that resolves a developer tool, or `xcodebuild`, and none
reads the host's Xcode selection. Skia's build receives its compilers by
path. Collider writes the Skia XCFramework itself, as it writes the SDK's.
Every cache a tool keeps gets an explicit path in the action's directory.
Compiles pass `-disable-sandbox`, because a plugin already runs inside the
action's profile and a second sandbox cannot be applied there.

The [inventory](collider-build-qualification.md#macos-environment-inventory)
leaves the prototype two questions. Foundation takes its temporary
directory from the system whatever the environment names, and `docc`
stages every archive through it: the prototype finds what gives an action
a temporary directory of its own there, or stages the archives itself.
SwiftPM starts `xcrun`, `xcode-select`, `git`, `codesign` and its own
sandbox whatever a recipe passes. The consumer check stays on the host.
The release check and the documentation's symbol build run it too, and the
documentation is a product: the prototype shows whether SwiftPM runs under
the profile, and otherwise takes the manifest's facts and the symbols from
the compiler directly.

Recipes map the developer directory and the SDK out of what they write, as
the link recipe maps the checkout. The Swift compiler keeps macro
expansions under the temporary directory and writes the path of a nested
one into the expansion's text. The prototype shows whether a prefix map
reaches that text. If none does, a compile's temporary directory takes a
name that follows from its key alone.

The OS build stays out of keys. Products come from Xcode's tools and SDK,
and the system supplies only what those tools load. A system program whose
output reaches a product moves to Collider's own code or a pinned tool. The
reproduction sweep across runner image updates holds that claim afterwards.

A denied read fails the action. Collider reads the kernel's denials for the
action's processes and prints each path with the failure.

**Gate.** Build a Swift framework, a C++ bridge, the Skia prebuilt, the SDK
slice, the documentation and an isolated lane under the profile, on a
hosted runner and on a developer's Mac whose Xcode matches the role.
Compare plans, resolved keys, output digests and run records across
independent cold caches. Repeat with Xcode at another path,
another user, a changed checkout path, a second Xcode selected for the
host, Homebrew and the Command Line Tools present and absent, and a
caller's environment that sets `SDKROOT`, `TOOLCHAINS`, `CPATH` and
`LIBRARY_PATH`. A header, library or tool that only the host holds must
fail the action that names it. Measure the cold selection, the warm
selection and an action's start against Phase 1's limits. On the hosted
runner, where Phase 1 measured neither a warm selection nor a start, one
job measures both paths. Resolve unexplained differences before replacing
the production path.

## Phase 3 — Confine every macOS build action

The declaration is already the sole build path on
[Linux](collider-architecture.md#linux-environment). Make the profile the
sole macOS build path. Move every Mac command to it and delete each
recipe's choice of isolation by role. Classify the lanes as Phase 1
recorded: an isolated lane runs under the profile, and a Metal or window
server lane stays native.

Replace the macOS role's survey with the facts the keys use and the
capabilities the confinement needs: Xcode's version and build,
`sandbox-exec`, System Integrity Protection, the authenticated root and
`/bin/bash` as the shell `/var/select/sh` names, which `/bin/sh` starts. A
host whose system volume is not sealed proves nothing about `/System` and
`/usr`, so it builds under keys of its own and publishes nothing. The
consumer check stays on the host, where SwiftPM's build service asks the
host's Xcode selection whatever a recipe passes: the check requires the
host to select the role's Xcode, and the
[Xcode selection step](../../.github/actions/select-xcode/action.yml)
switches a runner to it. Update setup, that step, the generated Collider
skill and the diagnostics together. Remove the prototype's alternative
execution path at cutover.

**Gate.** Extend the [invalidation matrix](collider-build-qualification.md#invalidation-matrix)
and compare actual executions against it. Record the initial macOS key
changes separately from these subsequent edits.

| Edit | Required effect |
| --- | --- |
| A Homebrew package, or a file under `/usr/local`, `/Library` or the home | No change to any macOS task. |
| A second Xcode installed, or selected for the host | No change to any key while the role's Xcode is present. The consumer check refuses a host that selects another. |
| A variable in the caller's environment | No change. |
| The Metal Toolchain installed, removed or updated | No change to any macOS task. |
| Xcode's version or build | Every task that reads Xcode changes. Linux, Android and portable keys remain. |
| The profile | Revalidate every recipe whose visible inputs or execution change. |
| A missing declared input | The action fails and names the path. Never substitute a host file. |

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
requires. Exercise an Xcode update and the return to the previous one. A
Mac that keeps another Xcode still builds under
[keys of its own](collider-build-qualification.md#hosts-that-differ-from-their-role).

**Gate.** Record the two-host results, update reach, missing capabilities,
reproduction and the cost comparison. Transfer the rules to
[Collider](collider-architecture.md), [CI](ci-architecture.md) and the
[toolchain policy](../architecture/nucleus-runtime-architecture.md#toolchains-and-artifacts).
Preserve repeatable checks in [build qualification](collider-build-qualification.md)
and retire this plan.
