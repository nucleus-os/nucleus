# Bitmeadow command-line tool plan

Status: active. Phase 1 passed static launch and capture on Linux and
macOS. Injection of the historical Mac display-link fault and native
Windows display evidence are deferred. Published
CLI v0.0.3 and SDK 0.0.5 passed [Cape Solis checks](#desktop-launch-execution-order)
on both desktops, Proton, Android and Web. The CLI now provisions the
Windows cross tools and GE-Proton independently of Steam on Linux x86_64.
Project generation is [deferred pending sample review](#phase-2--create-run-and-diagnose).

## Invariant

The eventual workflow for a new application is

```sh
bitmeadow new MyApp && cd MyApp && bitmeadow run
```

- `bitmeadow` serves applications built on the SDK. Collider builds the
  monorepo, and `nucomp` runs and controls the desktop. The CLI runs independently.
  Collider invokes it only as a consumer under test.
- A project the tool creates is an ordinary SwiftPM package. `swift build`,
  `swift run`, `swift test` and Xcode work on it without the tool, and it
  holds no file that only the tool reads.
- The tool adds no build flag. A setting every application needs belongs in
  the SDK package.
- The tool does not link Bitmeadow, so it starts at once and runs on a machine
  that cannot yet build an application.
- It works the same for an agent as for a person. Every command has a
  stable exit status, `--json` output and no prompt when its input is not a
  terminal.

## Decisions

- **Go, in the existing [module](../../collider/go.mod).** Build
  `collider/cmd/bitmeadow` alongside `collider/cmd/collider`. Ship
  `bitmeadow` as a single Apache-2.0 executable per host. It starts without
  Go, Swift, Collider or a source checkout. It can diagnose and provision
  the tools needed to build a Swift application.
- **The template travels with the SDK.** The SDK package holds the starter
  application, and the tool copies it from the version it selects. The
  release check builds and runs that template, so a published version never
  carries one that fails, and the tool needs no release when the API moves.
- **SDK selection.** `new` takes the newest published SDK version for the
  requested target and writes `exact:`, or `.upToNextMinor(from:)` from 0.1
  on. For an existing package, resolve Android artifacts against the exact
  SwiftPM selection. If that version has no Android artifacts, report
  compatible versions without changing the project. The
  [development build contract](swift-sdk-distribution.md#development-builds) owns temporary
  overrides for existing applications, independently of project generation.
- **One Swift version.** An SDK version [supports one](prebuilt-swift-sdk-plan.md#decisions),
  currently 6.4.4. `doctor` reads it from the SDK package and compares it
  with the compiler in use.
- **The tool asks before it installs.** It names the exact command and what
  it changes. On Linux it can install Swift through Swiftly. On macOS it
  names the Xcode version to install, because only the App Store or an Apple
  account provides it. `--yes` authorizes installation. Any required
  third-party license acceptance is separate.
- **No telemetry.** Resolve dependencies from the project's declared
  sources and the SDK's toolchain manifest. Contact only the selected
  device for deployment and observation. Keep logs and captures local.

## Shared Go packages

Both commands import reusable packages under `collider/internal/`. Each
owns its command tree, defaults and user-facing behavior. Extract a
package when both programs need the same operation. Move the existing
caller with it so fixes reach both programs.

| Shared operations | Policy that stays with each caller |
|---|---|
| Tool discovery, version checks, verified downloads, cache leases and locks | Collider selects pinned build environments. Bitmeadow selects published SDK requirements and asks before installing tools. |
| Process execution, cancellation, diagnostic formatting and JSON output | Collider owns sandbox and task execution. Bitmeadow owns application commands, exit codes and the public output contract. |
| Android SDK and NDK setup, ADB discovery, emulator lifecycle, install, launch and log collection | Collider owns test lanes, fixture identities and fault injection. Bitmeadow owns project selection, signing, app data and developer sessions. |
| Screenshot and Perfetto capture, trace parsing and device observations | Collider owns qualification thresholds and reference images. Bitmeadow reports the selected application's evidence and available capabilities. |

The [Android device package](../../collider/internal/androiddevice/)
selects an exact ADB serial or a sole connected device, starts a private
emulator, installs an APK with caller-selected flags, launches activities
and collects process logs, screenshots and Perfetto traces. A missing or
unauthorized selection fails without falling back to another device.
The caller chooses whether to retain the package or remove it at teardown.
The temporary SDK uses leased tools and a caller-supplied verified fetch.

Reuse [acquisition](../../collider/internal/acquire/download.go),
[cache storage](../../collider/internal/cache/cache.go) and
[process execution](../../collider/internal/process/command.go). Let
callers supply paths, tool versions, device identities and cancellation.
Keep shared operations independent of a Git checkout, Collider's task
environment and its account cache layout. Return typed results so each
command can render its own diagnostics without parsing the other's text.

Keep the module graph, framework compiler, internal product store, CI
and release machinery out of the public executable's dependency graph.
Keep application templates and public SDK version resolution on the
`bitmeadow` side. Test the transitive Go imports of the public command on
each shipping host and run the installed binary outside the repository.

## Commands

| Command | Result |
| --- | --- |
| `bitmeadow new NAME` | Deferred. A package with a window, a control, a test, a `.gitignore` and the agent instructions that name the SDK skill. It refuses a directory that is not empty. |
| `bitmeadow run` | Builds and opens the application. On macOS it assembles and ad hoc signs an application bundle below `.build`, so the Dock, the menu bar and permissions behave as in a shipped application. Program output stays attached. |
| `bitmeadow build -c release`, `bitmeadow run -c release` | An optimized desktop build, in SwiftPM's own spelling. The default is `debug`. |
| `bitmeadow run --check` | Ends after the first frame is on screen, with success, or with the reason no frame came. `--capture FILE` also writes that frame as a PNG. |
| `bitmeadow doctor` | Each requirement, whether it is met, and the command that meets it: Swift, the system version, the processor, the GPU and its driver, and on Linux the system libraries and a Wayland compositor. |
| `bitmeadow upgrade` | Moves the project to the newest SDK version and prints what each version between breaks, from their release notes. |
| `bitmeadow package` | A release build for distribution: a signed and notarized bundle on macOS, and an archive with its desktop entry on Linux. |

`swift package` keeps dependency editing and `swift test` keeps tests. Add a
command only where SwiftPM has none.

## Android application workflow

On Linux x86_64 run `bitmeadow build --platform android --json` at the
Swift package root. The development CLI implements `doctor`, `sdk install`,
`build`, `devices` and `run` for Android.
The [build](../../collider/internal/bitmeadowbuild/) requires an official
bitmeadow-sdk version and revision in Package.resolved satisfying
Package.swift. It leaves the lockfile unchanged.

Use one conventional executable target under `Sources/<target>` with
only the Bitmeadow product dependency. Supply `Android/application.json`,
as the [samples](https://github.com/bitmeadowhq/samples) do. The entry names the Swift App type. Place optional assets and resources
in `Android/assets` and `Android/res`. The SDK supplies the activity and
manifest. Custom targets, plugins, SwiftPM resources and release signing
remain outside this build path.

Start with a locked package, Git, tar and JDK 17 on a compatible Linux
x86_64 host. The pinned Swift distribution targets Ubuntu 26.04. Install
the host libraries it requires. Run from the project root.

```sh
bitmeadow doctor --platform android --json
bitmeadow doctor --platform android --yes
bitmeadow build --platform android --json
```

The first command checks without downloading. It exits nonzero when
anything is missing. JSON returns `ready` and a list of `checks` with
each component's name, path or problem. Add `--device SERIAL` to require
an eligible ADB target. Building requires no connected device.

`--yes` permits the [provisioner](../../collider/internal/bitmeadowdoctor/)
to fetch the locked Git commit if SwiftPM has no checkout, verify the
release ZIP, then acquire missing tools. The CLI prefers compatible
installed tools. It can provision Swift, the Android Swift SDK, the NDK,
Android platform and build tools, platform tools including ADB, Gradle
and the Maven artifacts. It leaves the system JDK and OS packages to
the host. SDK 0.0.2 includes the Android descriptor.

The Linux cache defaults to `$XDG_CACHE_HOME/bitmeadow/android` or
`~/.cache/bitmeadow/android`. Its `sdks` directory holds SDK versions.
Tool entries depend on the selected archive pins. The Swift Android
bundle also depends on the NDK location it links to. Builds discover
these paths automatically without changing shell startup files or
installing system packages. Explicit local inputs remain available.

- Set `BITMEADOW_ANDROID_SDKS` to override the SDK root with an absolute path.
  For an SDK commit carrying the [Android descriptor](swift-sdk-distribution.md#publication-contract),
  resolve SwiftPM dependencies into the default `.build/checkouts` directory.
  Run `bitmeadow sdk install --platform android --archive BitmeadowAndroid-arm64-v8a.zip`.
  The CLI needs Git and a local ZIP. It reads the locked commit even when
  the working tree differs. Each version has an `installation.json` receipt
  binding the revision and manifest digest. Reinstalling checks the existing
  version. A conflict leaves it intact.
- Set `BITMEADOW_SWIFT_SDKS` to the directory containing
  `swift-6.4.4-RELEASE_android.artifactbundle`. Set `ANDROID_NDK_ROOT`,
  `ANDROID_HOME` and `JAVA_HOME` to absolute tool roots. Use Swift 6.4.4,
  NDK 30.0.16248370, build tools 37.0.0, JDK 17 and Gradle 9.5.0.
  Put swift, swiftc and gradle on PATH. Populate the Gradle cache or
  point `BITMEADOW_GRADLE_INIT` to an init script for a local Maven mirror.

The CLI stages a fresh Swift build and verifies the debug signature before
replacing `.build/android/<target>-debug.apk`. JSON reports `apk`,
`applicationId`, `sdk`, `revision` and `sha256`. Use the same project for launch.

Keep the Android debug key across builds. The CLI defaults
`ANDROID_USER_HOME` to `$HOME/.android` and `GRADLE_USER_HOME` to
`$HOME/.gradle`, including when the JVM resolves a different account
home. Explicit absolute paths take precedence. Preserve the original
key when changing homes. A signing conflict must leave app data intact.

```sh
bitmeadow devices --json
bitmeadow run --platform android --device "$SERIAL" --check --capture beacon.png --json
```

The CLI looks for adb in `ANDROID_HOME/platform-tools` and then on PATH.
Discovery reports serial, state, API, ABIs and eligibility. Launch requires
an authorized Android 17 transport advertising arm64-v8a. Explicit
selection never falls back to a different transport. The CLI selects
before building and uses that serial for every subsequent operation.

Every run checks presentation and exits with the app running. JSON adds
`serial`, `pid`, `presented` and the optional `capture` path. Capture
writes the focused display after confirmation. An animation can advance
between presentation and capture. Logs, managed emulator commands,
standalone screenshots and profiling remain planned.

| Command | Observable result |
|---|---|
| `bitmeadow sdk install --platform android --archive FILE` | Install a verified local release ZIP. JSON returns the SDK version, revision and installation path. |
| `bitmeadow doctor --platform android` | Check the selected SDK's toolchain requirements, ADB access and target capabilities. Explain missing or incompatible components. |
| `bitmeadow devices` | List connected devices and emulators by serial, authorization, ABI, Android version and available capabilities. |
| `bitmeadow build --platform android` | Compile the consumer and return the signed APK path, application ID, selected SDK and build identity. No device is required. |
| `bitmeadow run --platform android --device SERIAL` | Install and launch on that target. Preserve data across compatible updates. Support `--check` and `--capture FILE`. |
| `bitmeadow logs --device SERIAL` | Stream the application's logs for the selected launch. |
| `bitmeadow screenshot --device SERIAL` | Capture the focused application on explicit request and report the output path, dimensions and density. |
| `bitmeadow emulator start` | Start a managed, headless guest and return its identity. Support an explicit `--window`, plus `status` and `stop` for owned guests. |
| `bitmeadow profile --platform android --device SERIAL` | Capture a local Perfetto trace on a physical device and report available render, GPU and presentation evidence. |

Without `--device`, select the sole eligible target or report the
alternatives. Never replace an unrelated installation, erase data to
work around a signing conflict, or stop someone else's emulator. Use
stable per-developer debug signing across rebuilds. Keep release signing
separate. A failed install must never open the previous build as if it
were current.

Share the [guest ownership and observation rules](../platforms/android/android-swift-java-qualification.md#repeatable-ui-iteration)
with the internal tooling. A standalone session owns its AVD, ports and
cleanup. Use bounded waits for the installed revision, process and
surface generation. Return them in `--json` with status, diagnostics and
artifact paths. Check focus before a requested capture and explain any
whole-display capture scope. Keep virtual evidence to correctness.
Follow the [physical tracing rules](../platforms/android/android-swift-java-qualification.md#physical-presentation)
for pacing. Report unavailable tracks explicitly.

## Standalone CLI distribution

[bitmeadowhq/cli](https://github.com/bitmeadowhq/cli) is the public
distribution repository for installation instructions, bootstrap scripts
and GitHub Releases. The Go implementation and candidate builds stay in
Bitmeadow. Numbering starts at v0.0.1, published on 2027-01-02 as the
first release named Bitmeadow. The owner deleted the six releases before
it, made under the platform's earlier name, and began the distribution
repository's history again. The public installers
[verified v0.0.1](https://github.com/bitmeadowhq/bitmeadow/actions/runs/53239994584)
on Linux x86_64, macOS arm64 and Windows x86_64. A CLI version this plan
records as evidence is one of the deleted ones unless it was published
later.

The earlier CLI v0.0.1
matched the local build byte for byte. The public installers verified
the signed release and `bitmeadow update --check --json` reported the
installed version as current on Linux x86_64, macOS arm64 and Windows
x86_64. CLI v0.0.2
passed [installation on all three hosts](https://github.com/bitmeadowhq/cli/actions/runs/50977294372).
An isolated Linux installation detected and applied the v0.0.1 to
v0.0.2 update. Verify macOS and Windows upgrades separately.

Android SDK Phase 3 exercises the Linux candidate first. CLI Phase 3
applies the same contract across hosts. Installing the executable and
building for a target have separate requirements. Android builds currently
require Linux x86_64. Windows application support follows the Windows SDK.

From a clean checkout run
`collider --go-tool run ./cmd/bitmeadowpackage -version v0.1.0-dev.1`.
Choose an unused version or pass a fresh `-out` directory relative to
`collider/`. The default output is `.bitmeadow/cli/<version>/` at the repository
root. Repeated Linux builds produced identical executables and manifests.
The Linux binary started in an empty offline sandbox. The Mac built and
ran the same arm64 bytes as the Linux cross-build. The hosted Windows
runner started the installed x86_64 CLI and verified its identity.
Local digests establish byte identity only. Release trust still
requires verified provenance.

Start from a trusted host executable and independently trusted SHA-256
digest of each local manifest. Keep the older candidate for rollback.
For example, on Linux with two candidate directories:

```sh
"$old/bitmeadow-linux-amd64" install --manifest "$old/manifest.json" --sha256 "$old_digest"
export PATH="$HOME/.bitmeadow/bin:$PATH"
bitmeadow update --manifest "$new/manifest.json" --sha256 "$new_digest"
bitmeadow update --rollback --manifest "$old/manifest.json" --sha256 "$old_digest"
```

The installer verifies the manifest, host, size, digest and staged
executable identity before switching. It prints the PATH change and
leaves shell profiles alone. Local installation, update and explicit
rollback passed on Linux, macOS and Windows. The offline Linux sandbox restored
the original bytes. The lifecycle test covers cancellation, wrong
targets, corrupt artifacts, identity mismatch and preservation of
`Package.resolved`.

Windows denied direct replacement of the running executable. Use
`ReplaceFileW` with a sibling `bitmeadow.exe.previous` to retain the mapped
image. Restore it if Windows moves the original but cannot activate the
staged file. The next successful update reuses the backup path. Explicit
rollback still verifies the selected older candidate against its pinned
manifest.

The [CLI delivery workflow](../../.github/workflows/cli-candidate.yml)
stages the three executables, `manifest.json` and `provenance.json`.
Preview with `gh workflow run cli-candidate.yml --ref main`. Review the
run summary. The publisher reads the latest signed CLI manifest, advances
the patch number within v0.0.x and lists commits touching the executable's
Go packages across the three targets, its module files or its packaging
command. Tests and Markdown alone do not advance the release.

Only for an approved release, run
`gh workflow run cli-candidate.yml --ref main -f publish=true`.
The dispatch builds the current main revision. With no input changes
it keeps the public version and checks its installation. Deliveries run
one at a time. After a failure inspect the job log and start a fresh
dispatch. An incomplete draft can resume. A public release stays immutable.
The installers use GitHub CLI to verify the manifest and
executable against the same workflow, GitHub-hosted runner, main ref and
source revision before executing any downloaded code. The signed manifest
binds the executable digest to the requested host.

`bitmeadow update --check --json` verifies the latest stable manifest and
reports the installed and available versions. `bitmeadow update` fetches
the selected executable from that exact tag only for a newer version.
Both require `gh`. Verify public installation and discovery on Linux,
macOS and Windows with the distribution repository's verification workflow.

1. **Package locally.** Give the CLI its own version. Report it, the source
   revision and host target through `bitmeadow --version` and its JSON form.
   Have Collider build one executable each for Linux x86_64, macOS arm64
   and Windows x86_64. Emit a machine-readable release manifest mapping
   each target to its artifact, size and SHA-256 digest. Check that the
   executable agrees with the manifest. Start with local files before
   provisioning release infrastructure.
2. **Exercise installation.** Install into a user-owned directory without
   elevation. Print the PATH change needed for the current shell. Test
   startup with no Go, Swift, Collider or Bitmeadow checkout on each host.
   Verify the artifact before switching versions. Reject corrupt downloads
   and wrong targets, preserve the working install across interruptions
   and test rollback, including replacement of a running Windows CLI.
   Only `bitmeadow update` checks for CLI updates. Leave the project's SDK
   selection and `Package.resolved` intact. `bitmeadow upgrade` owns SDK changes.
3. **Qualify and publish.** CI builds and tests candidates without publishing.
   For an explicitly approved CLI release, verify protected-main provenance
   and publish the tested bytes, manifest, checksums and provenance together.
   Keep versioned artifacts immutable. Verify the public installer against
   trusted provenance and the artifact digest, then repeat the consumer
   check using the public downloads. SDK publication is a separate operation.

## Desktop launch execution order

1. Build and test the native samples with stock SwiftPM on Windows against
   the published SDK. Complete with 0.0.4. Cape Solis exposed competing
   Vulkan symbols in 0.0.3. The lazy loader now supplies `vulkan.lib`.
   [Five Windows applications built and three tests passed](https://github.com/bitmeadowhq/bitmeadow-sdk/actions/runs/51212155565/job/158181246914).
2. SDK 0.0.5
   reports presentation and copies the same submission for capture. Static
   windows passed without input. A missing Wayland display reported the
   failed connection and exited without a receipt.
3. CLI v0.0.3
   uses SwiftPM's locked product and supervises checked launches. Published
   [installation and update discovery](https://github.com/bitmeadowhq/cli/actions/runs/51229515993)
   passed on all three desktop hosts.
4. Collider and the CLI share Windows compiler inputs and Proton sandbox
   construction. The SDK consumer passed automatic selection and each
   required API. Cape Solis produced the same PNG for each API as its
   corresponding candidate capture.
5. [Cape Solis](https://github.com/bitmeadowhq/samples/tree/55a6b79/cape-solis)
   ran from independent samples checkouts using those published versions.
   Run `bitmeadow run --check --capture first.png --json` with a fresh path
   per target. The [native workflow](https://github.com/bitmeadowhq/samples/actions/runs/51233850822)
   also builds the application with the public CLI on all three hosts.

| Target | Presentation evidence |
|---|---|
| Linux Wayland, RTX 4090, Vulkan | Physical display and 1884 × 1949 PNG. The stacked layout grew the illustration while retaining three waypoints. |
| Mac Studio, Metal | Physical display and 1600 × 1200 PNG with the side-by-side layout. |
| Windows x86_64 | Hosted SwiftPM and CLI builds and SwiftPM tests passed. Native display capture is deferred. |
| Proton Experimental 27263902, RTX 4090 | Private Xvfb, 792 × 566 PNG with Vulkan, confirmed by host diagnostics. |
| Android 17 Google APIs 37.2 | Headless emulator, Lavapipe Vulkan, 720 × 1280 PNG. Nightfall, text entry, rotation and cold note restoration passed. |
| Pixel 7 Pro, Android 17 arm64 | In-place update and physical presentation passed. The focused app's 1440 × 3120 screen capture showed the coastline, note field and waypoint list. |
| WebGPU, Chrome 159 | Headless 780 × 437 canvas PNG matched the [gallery](https://bitmeadowhq.github.io/samples/cape-solis/) capture. |

## Phase 1 — Report the first frame

The [desktop receipt](../architecture/bitmeadow-runtime-architecture.md#presentation-clocks)
joins the display outcome and optional frame copy. A new private directory
per invocation prevents an old image satisfying a new check. The Windows
consumer under Proton verified the receipt and copy dimensions. Verify Windows on a native
display separately. Every published SDK writes this receipt.

On the Linux workstation and Mac Studio, a static SwiftPM window opened,
presented, produced a nonuniform PNG and closed. The first submission
was discarded during startup on both systems. Keep the check live until
a replacement presents. The opt-in display check uses
`collider build sdk.slice.linux --output sdk.slice.linux:package=.bitmeadow/launch-linux.tar`
from the repository root, then from `collider/` run
`collider --go-tool test ./internal/bitmeadowrun -run '^TestDisplayLaunch$' -count=1 -args -display-package ../../../.bitmeadow/launch-linux.tar`.
For macOS replace `linux` with `macos` in both commands. This test opens a
window on the host display.

The SDK's hosts report that a window's first frame reached the screen, and
can write that frame to a file. The contract is the same on every platform
and names the failure when no frame comes: no display, no suitable GPU, or
a surface error.

Keep the macOS first-frame presentation check. The historical
[display-link fault](prebuilt-swift-sdk-plan.md#phase-3--ship-the-macos-archive)
involved a frame-rate range AppKit rejected. MacHost corrected the range
and subsequent windowed checks passed. Defer fault injection until a
current build reproduces the failure or a crash report implicates the
display-link range again.

The [Android qualification lane](../platforms/android/android-swift-java-qualification.md#phase-3--qualify-on-device)
pairs a live submission with a screen observation for two known scenes.
The [Android launch check](../../collider/internal/bitmeadowrun/launch.go)
compares the installed base APK digest with the build result before
starting a fresh process. It checks SurfaceFlinger for a completed
presentation on a new SurfaceView buffer layer belonging to the SDK
activity. Recheck process, layer and focus before success and after
capture. Missing layer evidence fails the check.

**Gate.** A windowed client passes the check on macOS and Linux.
A launch without a presented frame fails. On Android bind the
report to the newly launched app's SurfaceView. Reject an activity start,
a previous process's frame and a frame from a revoked surface as evidence.

## Phase 2 — Create, run and diagnose

Defer `new` and the SDK starter template until review of the
[public samples](https://github.com/bitmeadowhq/samples) identifies a
project structure we want new applications to follow. Review how the
samples organize shared code, platform entry points, resources and tests.
Check that developers can build, run and modify them using the published
SDK and CLI. A successful first frame alone cannot settle those choices.

Continue qualifying `run`, `doctor` and installation with existing samples.
Once the sample review supports a starter project, put the template in
the SDK package and implement `new`. The
release check creates a project with the tool from the candidate, builds it
with the tool and with plain SwiftPM, and runs its test.
Use the SDK integration for the Android build and the shared device
packages for discovery, installation and launch. Test one authorized
device, multiple devices, an unauthorized device and an incompatible
ABI. Keep the SDK version selected by the project throughout.

**Gate.** In a clean Ubuntu 26.04 container and on a Mac with Xcode alone,
`new` and `run --check` succeed with the commands `doctor` prints and nothing
else. A wrong Swift version, a missing library and a missing display each
produce one message that names the remedy.

## Phase 3 — Install

Qualify [standalone CLI distribution](#standalone-cli-distribution) on
each host. Offer a one-command user install and a Homebrew formula.

Record the time and the bytes from a clean machine to the first frame, split
into the tool, Swift, the SDK and the build. Report them for a fast and a
limited connection. Then reduce the largest part that is ours.

**Gate.** Install the binary on a clean Linux machine with only system
tools. Require `doctor --json` to identify missing Swift without Go,
Collider, private credentials or a Bitmeadow checkout. After provisioning,
`new` and `run --check` succeed in a clean container and on a fresh
macOS account. On Linux exercise the
[standalone Android launch](android-sdk-and-samples-plan.md#phase-3--launch-from-a-standalone-checkout)
without a source checkout. Removing the tool leaves the developer's
projects, credentials and independently installed tools intact.

## Phase 4 — Teach agents

Add a `new-bitmeadow-app` skill to the [SDK repository's plugin](swift-sdk-distribution.md#decisions).
It covers the path from a request to a running application: install the tool,
run `doctor`, create the project, change it, and confirm the result with
`run --check --capture`. API guidance stays in the `bitmeadow-sdk` skill, which
it names.
Exercise Android logs, screenshots and warm emulator iteration from a
noninteractive session. Add physical profiling once the application
reports stable frame identity. Include an example that recovers from
a failed deploy without losing application data.

**Gate.** An agent given the skill and one sentence describing an
application, in a clean container with a virtual display, produces one whose
captured frame shows what was asked. Repeat with three different requests
and record where it needed a correction. Fix each in the tool, the
template or the SDK before adding words to the skill.

## Phase 5 — Package for distribution

Build `package` on the identity and signing the developer supplies. Keep
credentials in the system's keychain, never in the project or a log.

**Gate.** A bundle made on one Mac opens on another without a warning. A
Linux archive runs on a clean desktop with no Swift installation.

## Windows

The [Windows archive](prebuilt-swift-sdk-plan.md#phase-5--add-the-windows-archive)
shipped in SDK 0.0.3. Run `bitmeadow run --platform windows` on Windows.
On Linux x86_64, `bitmeadow build --platform windows --proton` builds a
single Swift executable target depending on Bitmeadow. Cape Solis built
against the published 0.0.4 archive. The CLI reads the checksum and link
order from the pinned SDK manifest. It uses Swift 6.4.4 and lld-link.
Run `bitmeadow doctor --platform windows --proton` inside the resolved
package to inspect the host and the per-user cache. Install Swift 6.4.4,
lld-link, dpkg-deb, tar, bubblewrap and Xvfb on the Linux host. Doctor
reports the sandbox and GPU separately. The CLI selects the only render
node or the only GPU driving an enabled display. If ambiguous, set
`BITMEADOW_TEST_DRM_RENDER_NODE` to the NVIDIA display GPU's render node.

After accepting the Microsoft license, provision the missing inputs with

```sh
XWIN_ACCEPT_LICENSE=1 bitmeadow doctor --platform windows --proton --yes
```

The [shared provisioner](../../collider/internal/winprovision/) verifies
pinned downloads, extracts Swift's Windows SDK and runtime, MSVC
14.44.17.14 and Windows SDK 10.0.26100.0, and publishes the complete
toolchain under the user's `bitmeadow-windows` cache. The CLI downloads
[GE-Proton11-19](https://github.com/GloriousEggroll/proton-ge-custom/releases/tag/GE-Proton11-19)
directly and verifies SHA-256 for the archive and installed tree. Steam
updates cannot change the runner. Later runs reuse these inputs without
license flags. Absolute `BITMEADOW_WINDOWS_ROOT` and `BITMEADOW_PROTON_ROOT`
overrides select an existing toolchain and verified runner respectively.
The latter accepts the pinned GE tree or Collider's normalized Valve
Proton Experimental build 27263902. Doctor never installs into an override.

CLI v0.0.4
passed [public installation checks](https://github.com/bitmeadowhq/bitmeadow/actions/runs/51271049133)
on Linux, macOS and Windows. Starting with an empty Windows cache, the
published Linux executable provisioned the toolchain and runner for an
independent Cape Solis checkout on SDK 0.0.5. Doctor selected the RTX 4090
on a two-GPU host. With that node pinned and no toolchain or runner
overrides, the application reported presentation and captured a
792 × 566 PNG that showed the landscape and waypoint list.
The sandbox uses bubblewrap, a disposable prefix and
XWayland or X11. Checked runs use private Xvfb. No prefix data persists.
`--graphics` ended with the Direct3D 12 path it selected.
A Proton result cannot qualify the native Windows host.

## Web

CLI v0.0.2 builds [Web applications](swift-sdk-distribution.md#web-distribution)
with `bitmeadow build --platform web --output DIR` on Linux x86_64.
An optional `--archive FILE` supplies the same verified bytes locally.
Use the application's existing SwiftPM lock.

Use `bitmeadow doctor --platform web` to inspect local prerequisites and
add `--yes` to acquire missing SDK and compiler downloads. Run
`bitmeadow run --platform web` to serve a fresh build on loopback until
interrupted. With `--check`, a disposable headless Chromium profile
checks the first WebGPU frame and exits. Add `--capture FILE` for a
canvas PNG. All three commands accept `--archive FILE` and `--json`.

With the [threaded Web SDK](../platforms/web/web-platform-qualification.md#threaded-sdk-delivery),
serve the [isolation headers](../platforms/web/bitmeadow-web-platform-plan.md#web-deployment)
in preview and check mode. Capture the worker's submitted canvas before
its texture expires. Propagate worker startup failures to the terminal and
JSON result. Keep one Web target without a threading option.

## Open decisions

Settle these before the phase that needs them.

- **Phase 2.** Whether `run` also rebuilds and relaunches when a source file
  changes. It shortens the loop most after the first run and adds a file
  watcher on each platform.
- **Phase 3.** Choose the installer address and whether Linux also gets
  a distribution package.
- **Phase 5.** Whether the first Linux package is an archive or a Flatpak.
