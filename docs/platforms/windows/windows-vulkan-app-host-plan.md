# Windows Vulkan app host plan

Status: deferred until the downstream engine core milestones
and the [hosted CI plan](../../collider/hosted-ci-plan.md) are complete.

## Invariant

A Nucleus application builds for Windows 11 on x86_64 from the same `App`,
`Scene`, and view source that runs on Linux, Android, and macOS. It renders
through the [shared Vulkan backend](../../architecture/nucleus-system-architecture-plan.md#platform-and-backend-independence),
presents through a Win32 surface swapchain, and receives windows, input, text services,
accessibility, clipboard, menus, and run-loop ownership from Win32. Windows on
arm64 is not a supported target.

Windows is Collider's third build role, **`windows-x86_64`**, and it builds
natively on Windows with the official toolchains: swift.org's Windows Swift
toolchain, and the MSVC toolset and Windows SDK. Every task that runs a
Windows tool belongs to that role, so the Windows role builds and tests every
Windows artifact and no other role builds for Windows; portable tasks, such as
the SDK release join, run on any role as they do today. It runs in two places
with one implementation:

- in protected-main CI, on GitHub-hosted Windows runners in the jobs
  `collider ci jobs` divides, which fetch the other roles' products from the
  product store, await them while they are produced, and publish their own;
- on a developer's Windows installation, from an ordinary clone. It fetches
  every published product anonymously, builds the rest, and keys what it
  builds by its own toolchains when they differ from the declared ones, as a
  macOS or Linux developer machine does. The developer's dual-boot Windows on
  the Linux machine is where Windows work is developed.

Hosted runners have no GPU. Windows tests that need none run in
protected-main CI; GPU, visual, and interactive behavior is qualified by the
user on the dual-boot installation, against protected main's fetched
products. No owned Windows machine or virtual machine joins CI.

Wine and Proton are not Windows, so nothing they run qualifies a Windows
artifact, and they are not used.

## Decisions

- **Vulkan, not Direct3D 12.** Windows is a new platform host on the existing
  Vulkan backend, not a new GPU backend.
- **Hard requirements.** Use the shared Vulkan 1.4 floor with dynamic
  rendering, synchronization2, timeline semaphores,
  `VK_KHR_win32_surface`, `VK_KHR_external_memory_win32`, and
  `VK_KHR_external_semaphore_win32`. Device creation fails without them.
- **C++ runtime.** Windows links the MSVC STL and the Universal CRT, because
  Swift's Windows C++ interoperability is built against the MSVC STL. This is
  the native toolchain rule in the
  [runtime architecture](../../architecture/nucleus-runtime-architecture.md).
  [Wasm interoperability](../web/web-platform-qualification.md#rendering-decision)
  needs a separate ABI check before linking C++.
- **Toolchain.** The Windows role builds with the swift.org Windows toolchain
  of the pinned Swift version, its `clang-cl` and `lld-link`, and the MSVC
  toolset and Windows SDK the runner image's Visual Studio Build Tools
  provide. Swift's Windows C++ interoperability is built and tested against
  exactly that pairing, which is why Windows builds natively instead of
  cross-compiling: no assembled target Swift SDK, no relicensed Microsoft
  headers, and a build tool in the Windows graph runs where it is built. A
  developer installs the same toolchain and Build Tools; setup checks both
  and fails clearly when either is missing or older than the pin.
- **Isolation.** Acquisition is a host action, as on the other roles. Build
  actions run in an AppContainer without network capabilities, the Windows
  isolation that matches the Linux role's offline sandbox: they reach only
  their declared inputs and their workspace, and never the network.
- **Clean machines.** A fresh GitHub-hosted runner is also a machine that has
  never seen the build, so installation, update, and removal are qualified
  there.
- **COM.** Win32 services implement COM interfaces through function-pointer
  vtables. That is an external C contract demanding `@convention(c)` entry
  points, so it is the permitted use of that convention. Every first-party C++
  seam still uses `std::function`.

## Phase 1 — Add the Windows build role

Collider builds, runs, and tests on Windows:

- **Role.** `collider/roles.json` declares `windows-x86_64`: the swift.org
  Windows toolchain installer's version and SHA-256, the Visual Studio Build
  Tools version, the MSVC toolset version (`VCToolsVersion`), and the Windows
  SDK version. Each becomes part of the keys of the role's tasks, as Xcode's
  build and Linux's package versions do.
- **Host check.** The role reads the installed Build Tools, toolset, and SDK
  through `vswhere` and the toolset's environment script, and the Swift
  toolchain's version from `swift --version`. A machine that matches is a
  producer; one that differs keys what it builds by what it has and keeps the
  results local, and a machine without the Build Tools or the toolchain fails
  with what it lacks.
- **Environment.** Build actions get the toolset's environment (`INCLUDE`,
  `LIB`, `LIBPATH`, and `PATH`) captured once from `vcvarsall.bat x64` per
  command, rather than inheriting a developer prompt.
- **Isolation.** Actions marked isolated run in an AppContainer without
  network capabilities, created through `golang.org/x/sys/windows` with
  access granted to the action's inputs and workspace only: the counterpart of
  the Linux role's `bwrap` sandbox.
- **Setup.** `collider setup` reports what differs from the role, and
  `--install` installs the pinned Swift toolchain after verifying its
  installer and the Build Tools workload through the Visual Studio installer.
- **Launcher.** `tools/collider.ps1` does what the shell launcher
  does: verifies the pinned Go, builds Collider into its cache, and runs it.
  The `collider` command resolves to it on Windows.
- **CI.** `cijobs` gains the Windows runner label, so the role's jobs appear
  when its tasks have work; the products action installs the pinned toolchain
  on Windows as it installs the Linux one.
- **Declarations.** Collider's framework declarations gain a Windows platform
  and condition Windows-only imports on it, and Windows-only C modules compile
  to nothing elsewhere, as the Linux-only modules do.

Gate: the `collider` check passes on a GitHub-hosted Windows runner; a
fixture package with a C++ target over the MSVC STL, Swift/C++
interoperability in both directions, and a Swift macro in its graph builds in
the AppContainer, cannot reach the network there, and its tests pass with
MSVC runtime validation, as `test.fixture.windows-x86_64` in protected-main
CI; and on the dual-boot installation the same task is fetched unchanged when
its toolchains match the role, and builds under a local key when they do not.

## Phase 2 — Build Skia for Windows

Enable the shared Swift Vulkan binding on this target. Generate protected
Win32 declarations from the same registry and import the matching platform
header only on Windows. Run [binding qualification](../../graphics/swift-vulkan-qualification.md)
against the Windows ABI and loader before using the offscreen backend.
Keep surface and handle transfer policy with the Win32 adapter.

`skia.prebuilt.windows-x86_64` builds Skia for `target_os="win"` with
`clang-cl` and the MSVC toolset, from the same pinned checkout and the same
recipe as the other roles, with Graphite on Vulkan and the DirectWrite font
manager, and without fontconfig and FreeType. Its tree holds the same headers
and one `.lib` per archive the other roles produce. The Windows font
integration supplies the text backend with a font manager created by
`SkFontMgr_New_DirectWrite`. The Skia bridge links the archives on Windows
as it does on Linux.

Gate: the Skia tests that need no GPU pass on the GitHub-hosted runner, and on
the dual-boot installation the user's run of the Graphite tests and the
offscreen Vulkan golden tests passes and matches the Linux geometry golden
images.

## Phase 3 — Add Win32 swapchain presentation to the Vulkan backend

Connect a minimal `PlatformAppHost` to a Win32 presenter in the Windows
platform tree. The presenter supplies the Win32 requirements, creates the
surface from an `HWND` and qualifies the queue against that surface. Reuse
the Vulkan device selection algorithm and the swapchain operations Android
uses. Keep Windows handles and pacing out of both shared implementations.

Vendor drivers implement the swapchain with DXGI flip-model presentation.
Recreate the swapchain on resize and DPI change. Present with FIFO by
default and mailbox where frame pacing selects it. Pace frames with
`DCompositionWaitForCompositorClock`.

Gate on the presentation contract tests on the dual-boot installation.
Use the shared selection algorithm unchanged with the Win32 requirements.
Keep Android surface, DMA-BUF, DRM syncobj and GBM implementations out
of the Windows build. A Win32 presenter edit must leave
the Linux and Android products reusable. The user qualifies the Swift
sample's live resize, multi-monitor DPI, minimize, restore and teardown.

## Phase 4 — Complete the Win32 platform host

Extend the same `NucleusWindowsHost` with desktop services.

- **Run loop.** `run()` owns the message loop.
- **Windows.** Each scene is a per-monitor-v2 DPI-aware `HWND`.
- **Input.** Pointer input arrives through `WM_POINTER`. Precision-touchpad and
  touch scrolling run through DirectManipulation, so inertia comes from Windows.
- **Text input.** A TSF text store over the platform-neutral editor maps
  composition to preedit and committed text to commit, with the same semantics
  as the text-input-v3 and `NSTextInputClient` adapters.
- **Accessibility.** A UI Automation fragment-provider projection consumes
  `AccessibilityTreeSnapshot` and `AccessibilityTreeUpdate`. Secure content is
  redacted before projection.
- **Clipboard and drag and drop.** These use OLE data objects and drop targets.
- **Menus.** Native window menus use the shared scene command vocabulary.
- **Cursor and appearance.** Cursor shapes, dark mode, and the accent color
  come from the system.

On Windows the `Nucleus` umbrella resolves this host as the default for
`App.main()`.

Gate: the input, text-store, accessibility, and clipboard translators pass
their behavior tests on the GitHub-hosted runner, and on the dual-boot
installation the user qualifies Narrator, the IME candidate UI, and touchpad
scrolling on a sample application.

## Phase 5 — Ship the Windows SDK slice

The [Swift SDK](../../distribution/swift-sdk-distribution-plan.md) gains a Windows slice beside
the macOS and Linux ones:

- `sdk.Windows` is the slice's platform: its manifest section is
  `os(Windows)`, and its binary is the Windows Skia archives as an artifact
  bundle of static libraries, as Linux's are.
- `sdk.skia-bundle.windows` and `sdk.slice.windows` build them, and
  `sdk.release` joins three slices instead of two; the join's rule that one
  path holds the same bytes in every slice is unchanged.
- `sdk.consumer.windows-x86_64` builds and runs the consumer fixture against
  the Windows slice alone, and `sdk.release-check.windows-x86_64` checks that
  slice in the release.

Gate: on a GitHub-hosted Windows runner the consumer fixture builds against
the published Windows slice and runs its GPU-free tests; the release holds
the three slices and evaluates on each platform to that platform's section
only.

## Phase 6 — Run NitroUI on Windows

The Windows role builds Hermes, as the
[Hermes runtime plan](../../frameworks/nitro-ui/hermes-runtime-plan.md)'s Windows phase describes, and
Nitro, Starlight, and Worklets with `clang-cl` against the MSVC STL for
Windows x86_64, and the [NitroUI platform](../../frameworks/nitro-ui/nitro-ui-platform-plan.md) runs in
`NucleusWindowsHost`.

Gate: the NitroUI platform tests that need no GPU pass on the GitHub-hosted
runner, and the user runs the NitroUI test applications on the dual-boot
installation.

## Phase 7 — Verify, package, and publish

The Windows role's protected-main jobs build Windows and run every Windows
test lane that needs no GPU. A Collider task produces an MSIX package with the
executable, the Swift runtime and native DLLs, Hermes bytecode, fonts, assets,
and notices, and publishes it to the product store.
A signing job in a protected environment signs it with Authenticode and
publishes it. Locally dirty or non-`main` packages never qualify for delivery.
The MSIX package identity and its executable names come from the single product
identity definition in the
[runtime architecture](../../architecture/nucleus-runtime-architecture.md#product-identity).

Gate: protected-main verification builds Windows and runs its GPU-free tests
on hosted Windows runners; the signed MSIX packages of the Swift and NitroUI
samples install, launch, update, and uninstall as a standard user on a
fresh GitHub-hosted Windows runner with no checkout, developer toolchain, or
WSL.
