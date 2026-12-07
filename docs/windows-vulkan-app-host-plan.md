# Windows Vulkan app host plan

Status: active.

## Invariant

A Nucleus application builds for Windows 11 on x86_64 and arm64 from the same
`App`, `Scene`, and view source that runs on Linux, Android, and macOS. It
renders through the Vulkan render backend produced by Phase 3 of the
[macOS Metal app host plan](macos-metal-app-host-plan.md), presents through a
Win32 surface swapchain, and receives windows, input, text services,
accessibility, clipboard, menus, and run-loop ownership from Win32.

The first contributor milestone builds and runs locally from PowerShell on Windows 11 x86_64 with WSL absent. The same Collider CLI owns selection, planning, and diagnostics. Physical Windows devices qualify runtime and GPU behavior. Protected-main execution and publication authority remain on the M2.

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
- **Build placement.** The native Windows role owns contributor execution. Mac-produced Windows artifacts and arm64 execution each have a separate qualification gate.
- **COM.** Win32 services implement COM interfaces through function-pointer
  vtables. That is an external C contract demanding `@convention(c)` entry
  points, so it is the permitted use of that convention. Every first-party C++
  seam still uses `std::function`.

## Phase 1 — Establish the Windows target toolchain

Add native Windows setup, launcher, and doctor support. Acquire and verify the
pinned x86_64 Swift compiler and SwiftPM, Windows SDK, linker, MSVC CRT and
STL, and native build tools. Select Windows target dependencies in the root
manifest. Implement Windows process launch and cancellation, path handling,
and user-local workspaces in the shared Collider engine.

Gate on a fresh checkout in a path containing spaces. Run setup and doctor from
PowerShell, compile and link the portable closure, and execute a Swift/C++ test
with MSVC runtime validation. Cancel a build, verify its subprocesses exit,
and run it again.

## Phase 2 — Build Skia for Windows

Host actions build Skia for `target_os="win"` on native x86_64 with
clang-cl and the acquired Windows inputs. The configuration enables Graphite
with Vulkan and the DirectWrite font manager, and disables fontconfig and
FreeType. Stage the render SDK under the host-local Windows x86_64 target root.

`TextRegistry.cpp` creates its platform font manager with
`SkFontMgr_New_DirectWrite` on Windows.

Gate: the Skia and Graphite test executables build locally. On Windows
hardware, the user's run of the offscreen Vulkan golden tests matches the
Linux geometry golden images.

## Phase 3 — Add Win32 swapchain presentation to the Vulkan backend

`NucleusRendererVulkan` gains a Win32 presenter modeled on the Android
swapchain presenter. It:

- creates the surface from an `HWND`;
- recreates the swapchain on resize and DPI change;
- presents with FIFO by default and mailbox where frame pacing selects it;
- paces frames with `DCompositionWaitForCompositorClock`.

Vendor drivers implement the swapchain with DXGI flip-model presentation. The
Linux-only DMA-BUF, DRM syncobj, and GBM paths remain absent from Windows
builds.

Connect the presenter to a minimal `PlatformAppHost` in
`core/platform-windows/`. Launch the Swift sample through Collider from
PowerShell and present its first Nucleus frame.

Gate: the presenter passes the presentation-backend contract tests. On
physical x86_64 Windows hardware, qualify live resize, multi-monitor DPI,
minimize, restore, and teardown.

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
- **Menus.** Use the shared scene command vocabulary for native window menus. Establish that portable vocabulary here if the macOS menu adapter is still pending.
- **Cursor and appearance.** Cursor shapes, dark mode, and the accent color
  come from the system.

On Windows the `Nucleus` umbrella resolves this host as the default for
`App.main()`.

Gate: the input, text-store, accessibility, and clipboard translators pass
behavior tests in the native Windows test suite. The user qualifies Narrator, the
IME candidate UI, and touchpad scrolling on a sample application.

## Phase 5 — Run React Native on Windows

Host actions build Hermes, ReactCommon, the React C++ platform, folly, glog,
fmt, double-conversion, yoga, worklets, and Reanimated with clang-cl against
the MSVC STL, for Windows x86_64. `NucleusReactRuntime` mounts into
`NucleusWindowsHost`.

Gate: the React Native runtime tests run on Windows hardware, and the user runs
the React Native reference application.

## Phase 6 — Package and sign

A Collider assembly action produces an MSIX package with the executable,
required Swift runtime and native DLLs, Hermes bytecode, fonts, assets, and notices. Authenticode signing belongs to the
release signing authority. Locally dirty or non-`main` packages never qualify
for delivery.

Gate: a fresh x86_64 developer machine builds, tests, and packages the Swift and
RN samples from source with Collider. On a second Windows machine with the
declared GPU and runtime prerequisites, a standard user installs, launches,
updates, and removes both packages without the checkout, developer toolchain,
or WSL.

## Phase 7 — Qualify Mac-produced Windows x86_64 artifacts

Status: deferred.

Acquire the digest-pinned Windows SDK, MSVC CRT and STL, official Windows
Swift runtime and modules, and matching lld-link on the Mac. Assemble the
x86_64 target Swift SDK. Run the same product recipes through the Mac-hosted
toolchain and qualify the resulting packages and test executables on x86_64
Windows hardware.

## Phase 8 — Qualify Windows arm64

Status: deferred.

Extend the Mac-produced Swift SDK, native dependency closure, tests, and MSIX
assembly to Windows arm64. On physical arm64 Windows hardware, qualify the
Swift and RN samples, offscreen goldens, presentation, input, accessibility,
and install/update/remove lifecycle against those exact packages.
