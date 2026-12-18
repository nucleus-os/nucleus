# Hermetic macOS builds

Status: active. Phase 1 is next. [Hermetic Linux builds](hermetic-linux-builds-plan.md)
passed its Phase 4 gate, which made a recipe's declaration of what an
action reads, writes and reaches the sole Linux build path.

## Invariant

The same macOS build inputs produce the same keys and bytes on a hosted
runner and a developer's Mac. Each build action reads the selected Xcode,
the sealed system volume and its declared inputs. It writes its own
directory and reaches no network. Native execution, Metal qualification
and external consumers still exercise the environments where the products
run.

Today the [macOS role](collider-architecture.md#roles) compares the selected
Xcode's version and build with its declaration, and a Mac action runs as an
ordinary process of the caller. The [sandbox](../../collider/internal/process/command.go)
is bubblewrap, and recipes ask for it on the Linux role alone. A Mac action
reaches the network and reads every file its user can. Framework actions
receive the user's home and temporary directory and find their tools
through `xcrun` and the host's Xcode selection. The [Skia SDK](../../collider/internal/skiasdk/task.go)
and [Vulkan generation](../../collider/internal/vulkan/task.go) recipes pass
the caller's whole environment. The [host survey](../../collider/internal/plan/host.go)
checks that the Metal Toolchain is installed, and its version enters no key.

[Mac link relocation](collider-build-qualification.md#mac-link-relocation)
holds a product to the same bytes from any checkout directory on one host.
Hosted reproduction repeats tasks on runners of one image family with Xcode
at one path. No record compares a hosted runner with a developer's Mac.

## Platform constraints

macOS grants a user no mount namespace. An action cannot run in a root
assembled from trees, and no path can be given another meaning. The
confinement is a Seatbelt profile that `sandbox-exec` applies before the
action starts. Every process the action starts inherits it and none can
leave it. A profile restricts what the host's paths allow and relocates
nothing. [Linux's rule](hermetic-linux-builds-plan.md#phase-3--prototype-reproducible-tool-and-system-inputs)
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
and the Command Line Tools installed. They shape the phases below. Phase 1
replaces them with the inventory.

| Probe | Result |
| --- | --- |
| A profile that denies by default and allows reading the system volume, Xcode and one scratch directory, with no network, no Mach service and a private home | `swiftc` compiled and linked a source that expands a toolchain macro. |
| A read outside the profile | `Operation not permitted` for data and metadata alike, where a Linux root reports no such file. The kernel logs each denial with the process, the operation and the resolved path, and `log show` prints them without privileges. |
| An allow rule marked for reporting | The same log names each allowed read. A profile that allows everything and reports it is the tracer. |
| A rule that names `/tmp` | It matches nothing. Rules match resolved paths, here `/private/tmp`. |
| A sandbox applied inside the profile | Refused. The compiler's own plugin sandbox failed and it reported the macro's implementation missing. With `-disable-sandbox` the same source compiled. |
| `xcrun` inside the profile | It writes its lookup cache to the per-user temporary directory whatever `TMPDIR` names. Refused there, it reported an unaccepted Xcode license. |
| A compile without a module cache path | The compiler chose the per-user cache directory and was refused. |
| The Metal compiler | It belongs to a toolchain with a version of its own, mounted under `/var/run/com.apple.security.cryptexd/mnt/` in a directory whose name ends in a random suffix. |
| The compiler's default header search | Xcode's toolchain and SDK alone. A Homebrew header named by an explicit search path was refused by name. |

## Phase 1 — Inventory inputs and define the host boundary

Run the macOS selection from an empty account cache under a profile that
allows everything and reports each file read, program started, Mach service
looked up and network operation. Run it on a hosted runner and on a
developer's Mac that holds Homebrew, the Command Line Tools and a second
Xcode. Join the kernel's reports to actions by process. Give every file and
program one owner: the system volume, the selected Xcode, the Metal
Toolchain, a declared input, a tool Collider pins, or the host. The last
class is the work of the later phases.

Record what the trace does not show. List each variable an action receives
and each one a tool reads. List each host path that reaches an output or a
key: the developer directory, the SDK, the Metal Toolchain's mount and the
per-user directories a tool chooses without a variable. List each program
the system owns whose output reaches a product, and each Mach service an
action needs with its reason.

Classify every operation, keeping the [Linux classes](hermetic-linux-builds-plan.md#phase-2--inventory-inputs-and-define-the-host-boundary).

| Operation | Owner and inputs |
| --- | --- |
| Bootstrap and acquisition | The host. The launcher, the pinned Go, Git, downloads, the Xcode survey and the Metal Toolchain's installation. |
| Compilation, linking, packaging and isolated tests | Offline actions under the profile with the selected Xcode, declared sources and products, private scratch and explicit outputs. |
| Metal and window server tests | Native host for the GPU and the window server. Bind results to the tested digests and host facts. |
| Applications and external consumers | Keep `collider run`, `collider lsp` and stock SwiftPM consumer qualification on the host. |

**Gate.** [Build qualification](collider-build-qualification.md) records the
procedure, the trace's totals by owner, each host-owned read with its
decision and each lane's class. It records the cold selection, the warm
selection and one action's start as the limits Phase 2 is measured against.

## Phase 2 — Prototype the confinement

Generate the profile from the declaration an action already makes for
[Linux](hermetic-linux-builds-plan.md#phase-4--replace-the-host-filesystem-in-build-actions):
what it reads, what it writes and whether it reaches the network. Linux
realizes the declaration with mounts and macOS with a profile. A recipe
differs between the roles only where a path cannot be remapped. The
profile's text is part of the recipe, so changing it changes keys.

The profile denies by default and names resolved paths.

- **Reads.** The system volume without `/usr/local`, the selected developer
  directory, the Metal Toolchain's mount, declared sources, consumed
  products, the tools Collider pins and the action's own directory. No
  other Xcode, no Command Line Tools, no `/Library/Developer`, no home.
- **Writes.** The action's own directory.
- **Reach.** No network and no Mach service. An action that needs a service
  names it with the reason.
- **Environment.** A fixed set: a private home and temporary directory in
  the action's directory, the system `PATH`, and the developer directory
  and SDK stated explicitly. Nothing passes from the caller.

Collider resolves the developer directory, the SDK and each tool's path
once, outside the profile. An action runs those paths. No action runs
`xcrun`, a shim that resolves a developer tool, or `xcodebuild`, and none
reads the host's Xcode selection. Collider writes the Skia XCFramework
itself, as it writes the SDK's. Every cache a tool keeps gets an explicit
path in the action's directory. Compiles pass `-disable-sandbox`, because a
plugin already runs inside the action's profile and a second sandbox cannot
be applied there.

Recipes map the developer directory, the SDK and the Metal Toolchain's
mount out of what they write, as the link recipe maps the checkout. The
role declares the Metal Toolchain's version beside Xcode's, and the tasks
that compile shaders key on it.

The OS build stays out of keys. Products come from Xcode's tools and SDK,
and the system supplies only what those tools load. A system program whose
output reaches a product moves to Collider's own code or a pinned tool. The
reproduction sweep across runner image updates holds that claim afterwards.

A denied read fails the action. Collider reads the kernel's denials for the
action's processes and prints each path with the failure.

**Gate.** Build a Swift framework, a C++ bridge, the Skia prebuilt, a Metal
library, the SDK slice and an isolated lane under the profile, on a hosted
runner and on a developer's Mac whose Xcode matches the role. Compare
plans, resolved keys, output digests and run records across independent
cold caches. Repeat with Xcode at another path, another user, a changed
checkout path, a second Xcode selected for the host, Homebrew and the
Command Line Tools present and absent, and a caller's environment that sets
`SDKROOT`, `TOOLCHAINS`, `CPATH` and `LIBRARY_PATH`. A header, library or
tool that only the host holds must fail the action that names it. Measure
the cold selection, the warm selection and an action's start against
Phase 1's limits. Resolve unexplained differences before replacing the
production path.

## Phase 3 — Confine every macOS build action

This phase lands after [Linux Phase 4](hermetic-linux-builds-plan.md#phase-4--replace-the-host-filesystem-in-build-actions),
when the declaration is the sole build path on Linux. Make the profile the
sole macOS build path. Move every Mac command to it and delete each
recipe's choice of isolation by role. Classify the lanes as Phase 1
recorded: an isolated lane runs under the profile, and a Metal or window
server lane stays native.

Replace the macOS role's survey with the facts the keys use and the
capabilities the confinement needs: Xcode's version and build, the Metal
Toolchain's version, `sandbox-exec`, System Integrity Protection and the
authenticated root. A host whose system volume is not sealed proves nothing
about `/System` and `/usr`, so it builds under keys of its own and publishes
nothing. Update setup, the [Xcode selection step](../../.github/actions/select-xcode/action.yml),
the generated Collider skill and the diagnostics together. Remove the
prototype's alternative execution path at cutover.

**Gate.** Extend the [invalidation matrix](collider-build-qualification.md#invalidation-matrix)
and compare actual executions against it. Record the initial macOS key
changes separately from these subsequent edits.

| Edit | Required effect |
| --- | --- |
| A Homebrew package, or a file under `/usr/local`, `/Library` or the home | No change to any macOS task. |
| A second Xcode installed, or selected for the host | No change while the role's Xcode is present. |
| A variable in the caller's environment | No change. |
| The Metal Toolchain's version | The tasks that compile shaders and their consumers change. Other keys remain. |
| Xcode's version or build | Every task that reads Xcode changes. Linux, Android and portable keys remain. |
| The profile | Revalidate every recipe whose visible inputs or execution change. |
| A missing declared input | The action fails and names the path. Never substitute a host file. |

## Phase 4 — Qualify clean hosts and Xcode updates

Run setup on a clean hosted runner and on a developer's Mac whose Xcode
matches the role. Resolve the same unedited revision on both by fetch
alone. Rebuild a representative task locally and match its stored digest.
Run protected and contributor verification, the sanitizers and the
reproduction sweep. Check native application loading, the external SDK and
[hardware qualification](hosted-ci-plan.md) separately.

Document how to move the role to another Xcode and Metal Toolchain, and
what a system update requires. Exercise an Xcode update and the return to
the previous one. A Mac that keeps another Xcode still builds under
[keys of its own](collider-build-qualification.md#hosts-that-differ-from-their-role).

**Gate.** Record the two-host results, update reach, missing capabilities,
reproduction and the cost comparison. Transfer the rules to
[Collider](collider-architecture.md), [CI](ci-architecture.md) and the
[toolchain policy](../architecture/nucleus-runtime-architecture.md#toolchains-and-artifacts).
Preserve repeatable checks in [build qualification](collider-build-qualification.md)
and retire this plan.
