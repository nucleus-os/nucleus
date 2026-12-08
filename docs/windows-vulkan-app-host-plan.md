# Windows Vulkan app host plan

Status: deferred until the [Nucleus engine core plan](nucleus-engine-core-plan.md)
and the [hosted CI plan](hosted-ci-plan.md) are complete.

## Invariant

A Nucleus application builds for Windows 11 on x86_64 from the same `App`,
`Scene`, and view source that runs on Linux, Android, and macOS. It renders
through the Vulkan render backend produced by Phase 3 of the
[macOS Metal app host plan](macos-metal-app-host-plan.md), presents through a
Win32 surface swapchain, and receives windows, input, text services,
accessibility, clipboard, menus, and run-loop ownership from Win32. Windows on
arm64 is not a supported target.

Windows is Collider's third build role, **Windows x86_64**, and it builds
natively on Windows with the official toolchains: swift.org's Windows Swift
toolchain, and the MSVC toolset and Windows SDK. Every task belongs to one
role, so the Windows role builds and tests every Windows artifact and no other
role builds for Windows. It runs in two places with one implementation:

- in protected-main CI, on GitHub-hosted Windows runners under the
  [hosted CI plan](hosted-ci-plan.md), which fetch the other roles' products
  from the product store and publish their own;
- on the developer's Windows installation, from an ordinary clone and the
  account's own store. The developer's dual-boot Windows on the Linux
  machine is where Windows work is developed.

Hosted runners have no GPU. Windows tests that need none run in
protected-main CI; GPU, visual, and interactive behavior is qualified by the
user on the dual-boot installation, against protected main's fetched
products. No owned Windows machine or virtual machine joins CI.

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

Collider builds, runs, and tests on Windows. `BuildRole` gains Windows x86_64,
whose tasks are the Windows targets. Host actions acquire the pinned Swift
toolchain and check the Build Tools; build actions run in the AppContainer
sandbox. `collider-setup` provisions a Windows clone, and Collider's own host
tests pass there. The root manifest selects Windows target dependencies.

Gate: on a GitHub-hosted Windows runner, Collider's host tests pass, and a
Swift package with a C++ target over the MSVC STL and Swift/C++
interoperability in both directions, and a Swift macro in its graph, builds
in the sandbox and its tests pass with MSVC runtime validation. A
protected-main job runs it on the Windows role, fetching the other roles'
products and publishing its own. The same build passes on the dual-boot
installation.

## Phase 2 — Build Skia for Windows

The Windows role builds Skia for `target_os="win"` with `clang-cl` and the
MSVC toolset, with Graphite on Vulkan and the DirectWrite font
manager, and without fontconfig and FreeType. The render SDK stages under the
Windows x86_64 target root. `TextRegistry.cpp` creates its platform font manager
with `SkFontMgr_New_DirectWrite` on Windows.

Gate: the Skia tests that need no GPU pass on the GitHub-hosted runner, and on
the dual-boot installation the user's run of the Graphite tests and the
offscreen Vulkan golden tests passes and matches the Linux geometry golden
images.

## Phase 3 — Add Win32 swapchain presentation to the Vulkan backend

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

Gate: on the dual-boot installation the presenter passes the presentation-
backend contract tests, and the user qualifies the Swift sample's live resize,
multi-monitor DPI, minimize, restore, and teardown.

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

## Phase 5 — Run React Native on Windows

The Windows role builds Hermes, ReactCommon, the React C++ platform, folly,
glog, fmt, double-conversion, yoga, Worklets, and Reanimated with `clang-cl`
against the MSVC STL for Windows x86_64. `NucleusReactRuntime` mounts into
`NucleusWindowsHost`.

Gate: the React Native runtime tests that need no GPU pass on the GitHub-hosted
runner, and the user runs the React Native reference application on the
dual-boot installation.

## Phase 6 — Verify, package, and publish

The Windows role's protected-main jobs build Windows and run every Windows
test lane that needs no GPU. A Collider assembly action produces an MSIX
package with the executable, the Swift runtime and native DLLs, Hermes
bytecode, fonts, assets, and notices, and publishes it to the product store.
A signing job in a protected environment signs it with Authenticode and
publishes it. Locally dirty or non-`main` packages never qualify for delivery.
The MSIX package identity and its executable names come from the single product
identity definition in the
[runtime architecture](nucleus-runtime-architecture.md#product-identity).

Gate: protected-main verification builds Windows and runs its GPU-free tests
on hosted Windows runners; the signed MSIX packages of the Swift and React
Native samples install, launch, update, and uninstall as a standard user on a
fresh GitHub-hosted Windows runner with no checkout, developer toolchain, or
WSL.
