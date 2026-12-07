# Windows Vulkan app host plan

Status: deferred until the [Nucleus engine core plan](nucleus-engine-core-plan.md)
and the [Linux x86_64 build host plan](linux-x86-64-build-host-plan.md) are
complete.

## Invariant

A Nucleus application builds for Windows 11 on x86_64 from the same `App`,
`Scene`, and view source that runs on Linux, Android, and macOS. It renders
through the Vulkan render backend produced by Phase 3 of the
[macOS Metal app host plan](macos-metal-app-host-plan.md), presents through a
Win32 surface swapchain, and receives windows, input, text services,
accessibility, clipboard, menus, and run-loop ownership from Win32. Windows on
arm64 is not a supported target.

The Linux build host builds Windows. Its x86_64 builder containers
cross-compile every Windows artifact for `x86_64-unknown-windows-msvc`: the
same architecture as the host, a different operating system, so a build tool in
the Windows graph builds for and runs on Linux. Windows tests run on Windows: a
Windows 11 virtual machine on the same host, under KVM, with the GPU the Linux
desktop does not drive passed through by VFIO, is the Windows test executor. It
starts from a pinned snapshot for each run, receives the built artifacts, runs
offline, returns results and logs, and reverts, as a container does. Windows
work is developed on the Linux host; the M2 neither builds nor drives it, and
alone signs and publishes, from the product bundle the Linux host hands it.

Wine and Proton are not Windows, so nothing they run qualifies a Windows
artifact, and they are not used.

## Decisions

- **Vulkan, not Direct3D 12.** Windows is a new platform host on the existing
  Vulkan backend, not a new GPU backend. This replaces the Skia-D3D12 direction
  in the [application runtime roadmap](app-runtime-roadmap.md).
- **Hard requirements.** The device must support Vulkan 1.3 with dynamic
  rendering, synchronization2, timeline semaphores,
  `VK_KHR_win32_surface`, `VK_KHR_external_memory_win32`, and
  `VK_KHR_external_semaphore_win32`. Device creation fails without them.
- **C++ runtime.** Windows links the MSVC STL and the Universal CRT, because
  Swift's Windows C++ interoperability is built against the MSVC STL. This is
  the rule every platform follows: each builds with its stock toolchain's C++
  standard library, as the
  [runtime architecture](nucleus-runtime-architecture.md) states.
- **Toolchain.** The builder compiles C and C++ with `clang-cl` and links with
  `lld-link` from its LLVM. Host actions acquire the Windows SDK and the MSVC
  CRT and STL from Microsoft's distribution after accepting its license, pinned
  by digest, and the Swift runtime and Windows SDK modules from the official
  swift.org Windows toolchain release of the pinned Swift version. Collider
  assembles them into a Windows target Swift SDK the Linux Swift compiler
  builds against. Microsoft's headers and import libraries stay in the build
  store; a package carries only the runtime DLLs Microsoft licenses for
  redistribution.
- **Why cross-compile.** The Windows build then runs in the Linux host's
  offline containers, beside the Linux build, with the same acquisition,
  identity, and caching, and no Windows machine joins CI. Chromium builds
  Windows from Linux the same way. swift.org publishes no Windows Swift SDK for
  Linux hosts, so the assembled SDK is Nucleus's own, and Phase 2 qualifies it
  before anything else depends on it. If Swift's Windows C++ interoperability or
  runtime cannot be built that way, the build moves into the Windows virtual
  machine with the official native toolchain, and this plan is rewritten at
  that gate.
- **Test executor.** Collider owns the virtual machine as it owns containers:
  image, snapshot, artifact and result transfer, cancellation, and logs. The
  guest has no network beyond the transfer channel and no credentials. Its
  Windows license is the user's.
- **Clean machines.** Installation, update, and removal are qualified on a
  GitHub-hosted Windows runner, a machine that has never seen the build.
- **Interactive behavior.** Narrator, the IME candidate UI, and touchpad
  scrolling are qualified by the user on the host's dual-boot Windows
  installation, against the same artifacts.
- **COM.** Win32 services implement COM interfaces through function-pointer
  vtables. That is an external C contract demanding `@convention(c)` entry
  points, so it is the permitted use of that convention. Every first-party C++
  seam still uses `std::function`.

## Phase 1 — Add the Windows test executor

Add a Collider backend that runs Windows test executables in a Windows 11 x86_64
virtual machine on the Linux build host: KVM, the second GPU bound to `vfio-pci`
and passed through, and a pinned guest image Collider builds once from the
user's installation media with an unattended setup, the GPU driver, and a guest
agent. Each run restores the snapshot, copies the artifacts in, runs them, and
copies results and logs out. Test lanes declare a Windows execution platform
and the planner places them on this backend.

Gate: a Collider test task runs a Vulkan device-query executable in the guest,
which reports the passed-through GPU with Vulkan 1.3 and the Win32 external
memory and semaphore extensions; the guest cannot reach any network beyond the
transfer channel; cancellation stops the guest; and the next run starts from
the unmodified snapshot.

## Phase 2 — Assemble the Windows target SDK

Acquire the Windows SDK, MSVC CRT and STL, and the official Swift Windows
runtime and modules on the host, and assemble the Windows target Swift SDK and
a `clang-cl` toolset. Select Windows target dependencies in the root manifest.

Gate: in the offline builder container, a Swift package with a C++ target over
the MSVC STL and Swift/C++ interoperability in both directions cross-compiles
and links for `x86_64-unknown-windows-msvc` with upstream SwiftBuild, a Swift
macro in its graph builds for Linux, and its test executable passes in the
Windows test executor with MSVC runtime validation.

## Phase 3 — Build Skia for Windows

The builder cross-compiles Skia for `target_os="win"` with `clang-cl` and the
acquired Windows inputs, with Graphite on Vulkan and the DirectWrite font
manager, and without fontconfig and FreeType. The render SDK stages under the
Windows x86_64 target root. `TextRegistry.cpp` creates its platform font manager
with `SkFontMgr_New_DirectWrite` on Windows.

Gate: the Skia and Graphite tests and the offscreen Vulkan golden tests pass in
the Windows test executor, and the goldens match the Linux geometry golden
images.

## Phase 4 — Add Win32 swapchain presentation to the Vulkan backend

`NucleusRendererVulkan` gains a Win32 presenter modeled on the Android
swapchain presenter. It:

- creates the surface from an `HWND`;
- recreates the swapchain on resize and DPI change;
- presents with FIFO by default and mailbox where frame pacing selects it;
- paces frames with `DCompositionWaitForCompositorClock`.

Vendor drivers implement the swapchain with DXGI flip-model presentation. The
Linux-only DMA-BUF, DRM syncobj, and GBM paths remain absent from Windows
builds. The presenter connects to a minimal `PlatformAppHost` in
`core/platform-windows/`.

Gate: the presenter passes the presentation-backend contract tests in the
Windows test executor, and on the dual-boot installation the user qualifies the
Swift sample's live resize, multi-monitor DPI, minimize, restore, and teardown.

## Phase 5 — Complete the Win32 platform host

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
their behavior tests in the Windows test executor, and on the dual-boot
installation the user qualifies Narrator, the IME candidate UI, and touchpad
scrolling on a sample application.

## Phase 6 — Run React Native on Windows

The builder cross-compiles Hermes, ReactCommon, the React C++ platform, folly,
glog, fmt, double-conversion, yoga, Worklets, and Reanimated with `clang-cl`
against the MSVC STL for Windows x86_64. `NucleusReactRuntime` mounts into
`NucleusWindowsHost`.

Gate: the React Native runtime tests pass in the Windows test executor, and the
user runs the React Native reference application on the dual-boot installation.

## Phase 7 — Verify, package, and publish

The Linux host's protected-main sweep builds Windows and runs every Windows
test lane in the executor. A Collider assembly action on the Linux host
produces an MSIX package with the executable, the Swift runtime and native
DLLs, Hermes bytecode, fonts, assets, and notices, and it travels to the M2 in
the Linux host's product bundle. The M2's release signing authority signs it
with Authenticode and publishes it. Locally dirty or non-`main` packages never
qualify for delivery.

Gate: protected-main verification builds and tests Windows on the Linux host;
the signed MSIX packages of the Swift and React Native samples install, launch,
update, and uninstall as a standard user on a GitHub-hosted Windows runner
with no checkout, developer toolchain, or WSL.
