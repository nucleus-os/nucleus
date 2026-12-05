# Windows Vulkan app host plan

Status: deferred.

## Invariant

A Nucleus application builds for Windows 11 on x86_64 and arm64 from the same
`App`, `Scene`, and view source that runs on Linux, Android, and macOS. It
renders through the Vulkan render backend produced by Phase 3 of the
[macOS Metal app host plan](macos-metal-app-host-plan.md), presents through a
Win32 surface swapchain, and receives windows, input, text services,
accessibility, clipboard, menus, and run-loop ownership from Win32.

Windows products cross-compile on the macOS host through Collider. Windows
execution, including GPU qualification, runs on physical Windows hardware as a
user-run handoff. Collider gains no Windows worker and no remote-execution
protocol.

## Decisions

- **Vulkan, not Direct3D 12.** Windows is a new platform host on the existing
  Vulkan backend, not a new GPU backend. This replaces the Skia-D3D12 direction
  in the [application runtime roadmap](app-runtime-roadmap.md).
- **Hard requirements.** The device must support Vulkan 1.3 with dynamic
  rendering, synchronization2, timeline semaphores,
  `VK_KHR_win32_surface`, `VK_KHR_external_memory_win32`, and
  `VK_KHR_external_semaphore_win32`. Device creation fails without them.
- **C++ runtime.** Windows links the MSVC STL and the Universal CRT, because
  Swift's Windows C++ interoperability is built against the MSVC STL. Collider's
  C++ runtime validation becomes per target. Linux, Android, and macOS assert
  libc++. Windows asserts the MSVC STL and rejects libc++.
- **Build placement.** Apple's Virtualization framework does not host Windows
  guests. Cross-compilation from the authoritative macOS checkout is therefore
  the only placement that preserves the single-builder model.
- **COM.** Win32 services implement COM interfaces through function-pointer
  vtables. That is an external C contract demanding `@convention(c)` entry
  points, so it is the permitted use of that convention. Every first-party C++
  seam still uses `std::function`.

## Phase 1 — Establish the Windows target toolchain

Host acquisition actions produce pinned local inputs:

- the official Swift for Windows runtime and modules for x86_64 and arm64;
- the official `lld-link` matching that toolchain;
- the Windows SDK headers and import libraries;
- the MSVC CRT and STL headers and libraries.

Each input is verified by digest. Collider assembles them into one Windows
target Swift SDK artifact with both architectures. `Package.swift` adds
`.windows` conditions wherever Phase 1 of the macOS plan introduced
per-platform settings.

The portable closure from macOS Phase 1 cross-compiles for both Windows
architectures. Collider packages its test executables into an archive for
execution on Windows.

Gate:

- The Windows lanes compile the portable closure and the C++ runtime
  validation passes.
- The user runs the test archive on Windows hardware.

## Phase 2 — Build Skia for Windows

Host actions build Skia for `target_os="win"` on both architectures with
clang-cl and the acquired Windows inputs. The configuration enables Graphite
with Vulkan and the DirectWrite font manager, and disables fontconfig and
FreeType. Output stages under
`~/.cache/nucleus/nucleus-native-sdk/windows-x86_64/render` and
`windows-arm64/render`.

`TextRegistry.cpp` creates its platform font manager with
`SkFontMgr_New_DirectWrite` on Windows.

Gate: the Skia and Graphite test executables cross-compile. On Windows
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

Gate: the presenter passes the presentation-backend contract test support in
the Windows test archive. The user qualifies live resize and multi-monitor DPI
on Windows hardware.

## Phase 4 — Implement the Win32 platform host

`core/platform-windows/` owns `NucleusWindowsHost`, which conforms to
`PlatformAppHost`.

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
- **Menus.** Window menus come from the scene command vocabulary that the macOS
  plan introduces.
- **Cursor and appearance.** Cursor shapes, dark mode, and the accent color
  come from the system.

On Windows the `Nucleus` umbrella resolves this host as the default for
`App.main()`.

Gate: the input, text-store, accessibility, and clipboard translators pass
behavior tests in the Windows test archive. The user qualifies Narrator, the
IME candidate UI, and touchpad scrolling on a sample application.

## Phase 5 — Run React Native on Windows

Host actions build Hermes, ReactCommon, the React C++ platform, folly, glog,
fmt, double-conversion, yoga, worklets, and Reanimated with clang-cl against
the MSVC STL, for both Windows architectures. `NucleusReactRuntime` mounts into
`NucleusWindowsHost`.

Gate: the React Native runtime tests run on Windows hardware, and the user runs
the React Native reference application.

## Phase 6 — Package and sign

A Collider assembly action produces an MSIX package with the executable,
Hermes bytecode, fonts, and assets. Authenticode signing belongs to the
release signing authority. Locally dirty or non-`main` packages never qualify
for delivery.

Gate: the package passes structural validation. The user installs, launches,
updates, and removes it on Windows hardware.
