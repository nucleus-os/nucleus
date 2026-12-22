# Windows Vulkan app host plan

Status: active. Phase 1 is in progress. Phase 3 render ownership passes the
Linux cross-build and headless Proton checks. Phase 4 is
complete, with DirectManipulation touchpad gestures and the native menu
bar deferred. Both paths run the application. Launch selection precedes
Phase 5. No part of the host, its build role or the
static SDK needs the downstream engine core. Linux already cross-compiles
and runs the [development experiments](../../graphics/native-render-qualification.md#windows-graphics-experiments)
under Proton. The [native role](#builder) builds every Windows product.

The Linux cross-build already reaches a running application ahead of the
native role. `framework.WindowsHostFixtureApp.deployed.windows.linux-x86_64`
links one static executable from the Windows Skia prebuilt, which the
native role builds and the Linux host fetches from the product store, the shared
Vulkan backend and `WindowsHost`, beside the `icudtl.dat` that Skia's
Windows ICU maps from the executable's directory. Under Proton on the RTX
4090 it opens a per-monitor-DPI `HWND`, presents through a Win32 surface
swapchain at the monitor's refresh, and delivers pointer and key input to
the fixture's button. Pacing uses a high-resolution waitable timer at the
monitor's refresh; compositor-clock pacing stays with Phase 3. Phases 2–4
judge this path against their gates once the native role builds it.

## Invariant

A Nucleus application builds for Windows 11 on x86_64 from the same `App`,
`Scene`, and view source that runs on Linux, Android, and macOS. It renders
through the [shared Vulkan backend](../../architecture/nucleus-runtime-architecture.md#platform-and-backend-independence),
presents through a Win32 surface swapchain, and receives windows, input, text services,
accessibility, clipboard, menus, and run-loop ownership from Win32. Windows on
arm64 is not a supported target.

Make Linux a first-class development host for Windows applications as
each [development check](#linux-development-checks) passes. Keep the
builder, Windows target ABI, execution environment and graphics backend
independent. Linux can test a fetched Windows build through Proton before
it can build one. A Linux-built executable can run on Windows even when
Proton lacks a required capability.

The native `windows-x86_64` role owns the reference build, authoritative
Windows tests and release artifacts. It uses swift.org's Windows Swift
toolchain, MSVC toolset and Windows SDK in two places:

- in protected-main CI, on GitHub-hosted Windows runners in the jobs
  `collider ci jobs` divides, which fetch the other roles' products from the
  product store, await them while they are produced, and publish their own;
- on a developer's Windows installation, from an ordinary clone. It fetches
  every published product anonymously, builds the rest, and keys what it
  builds by its own toolchains when they differ from the declared ones, as a
  macOS or Linux developer machine does.

Two places judge Windows behavior: protected-main CI on hosted Windows
runners, for every test that needs no GPU, and Proton on the Linux
workstation, for GPU, visual and interactive behavior on protected main's
fetched products. Together they stand for native Windows, and no plan tests
on a Windows machine of its own. No owned Windows machine or virtual machine
joins CI. A cross-build failure leaves the native build usable.

## Decisions

- **Vulkan first, then D3D12, then the SDK.** Qualify this host on the
  existing Vulkan backend. Keep HWND ownership, lifecycle and input
  independent of Vulkan. After Phase 4, the [D3D12 plan](../../graphics/d3d12-backend-plan.md)
  reuses this host for D3D12 through Dawn with DXGI presentation, and
  [graphics Phases 2–3](../../graphics/graphics-backend-architecture-plan.md)
  qualify both paths and select one at launch. Phase 5 follows them: the
  first Windows SDK slice ships both paths.
- **Vulkan requirements.** Use the shared Vulkan 1.4 floor with dynamic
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
  provide. Use this pairing as the ABI reference for both builders.
  Setup checks the tools for the selected builder and reports missing
  components before compilation.
- **Isolation.** Acquire inputs on the host. Run native Windows builds in
  an AppContainer and Linux builds in Collider's Linux sandbox. Both work
  offline with declared inputs. Run host generators and Swift macros on
  the builder. Keep tools that require Windows on the native role.
- **Clean machines.** A fresh GitHub-hosted runner is also a machine that has
  never seen the build, so installation, update, and removal are qualified
  there.
- **Text input through IMM32.** Composition arrives as `WM_IME_*`
  messages. Wine routes its input methods to applications through IMM32
  alone, so only IMM32 composition can be judged under Proton, and Windows
  serves IMM32 applications fully through its TSF compatibility layer. A
  TSF text store follows only for a capability IMM32 lacks, such as
  reconversion or touch-keyboard input scopes.
- **COM.** Win32 services implement COM interfaces through function-pointer
  vtables. That is an external C contract demanding `@convention(c)` entry
  points, so it is the permitted use of that convention. Every first-party C++
  seam still uses `std::function`.

## Builder

Windows products come from the native `windows-x86_64` role. Collider runs on
Windows and uses the toolset of the Visual Studio a hosted Windows runner
already carries. On a Linux workstation the same Windows Collider runs under
Proton, with the toolchains installed there under their own licenses.

Wine has the kernel facilities Collider needs: file locks, symbolic links,
atomic renames and jobs that end a whole process tree. It has no
AppContainer, so the Linux sandbox around Proton withholds the network there.
Nothing there limits what one action reads, so a build under Proton has keys
of its own, is never published and cannot show that a recipe is hermetic.

A cross-built archive also works. A Linux-built archive of the portable
stack, NucleusUI included, links into a client built by the stock Swift 6.4.4
toolchain on Windows and passes 800 runs across debug and release, with
Visual Studio 2022 and 2026. The native role is chosen because Microsoft's
[Build Tools terms](https://visualstudio.microsoft.com/license-terms/vs2026-ga-diagnostic-buildtools/)
limit build machines to ones the licensee owns, has hosted on Azure, or has an
outsourcer dedicate to it, and do not say whether a hosted Linux runner that
downloads the toolset qualifies. They also forbid sharing the software, so no
public store or cache holds it.

CI runs on GitHub's `windows-2025-vs2026` image, which carries the 14.44
toolset beside Visual Studio 2026's own. Build with 14.44, where Swift's C++
interoperability compiles and runs on that image. The newer toolset's C++
library requires Clang 22 and Swift 6.4.4 has an older one, so every C++
standard header fails there, with or without Nucleus. A client without C++ of
its own builds with either.

## Linux development checks

Use one target graph and one set of fixtures. For each phase below,
establish the hosted reference build for qualification. Linux development
experiments can precede it. Preserve their [results and limits](../../graphics/native-render-qualification.md#windows-graphics-experiments)
separately. Change one variable at a time.

| Producer | Runner | Question |
| --- | --- | --- |
| Windows | Hosted Windows runner | Does the reference pass its tests? |
| Windows | Linux with Proton | Does the reference pass the GPU, visual and interactive checks? |
| Linux | Hosted Windows runner | Does the cross-build meet the reference ABI and behavior? |
| Linux | Linux with Proton | Can a local source edit complete the development loop? |

Bind each result to the executable, DLLs, assets and fixture digests.
Only run reviewed, trusted cross-builds in a dedicated hosted Windows
job under the existing CI trust rules. Keep release signing and product
publication on the native path.

Pin [Proton](https://github.com/ValveSoftware/Proton) and its runtime.
Use a clean, disposable prefix per test selection. Record the launch
environment, display path, GPU and driver, process exit, diagnostics and
fixture outputs. Bound startup and teardown, collect failures and stop
child processes. Keep user prefixes, credentials and developer DLL search
paths out of the test. A missing capability leaves that check unavailable.
Never relax product requirements to pass it.

Collider's `winproton` package owns that runner: the pinned tree in
`.nucleus/windows-proton`, imported once from a Steam depot and never
removed by a run that only uses it, and the sandbox, with a private prefix,
no network and one NVIDIA GPU. `test.windows-host.proton.linux-x86_64` runs
the Linux-built `WindowsHostFixtureApp` there, each run in a prefix and on
an X server of its own. The fixture checks itself through the Win32 calls a
person's actions reach the window by, closes its window once its check
passes, and the lane passes only on exit 0 within its bound:

- `--press-check` clicks the button through `SendInput`;
- `--presentation-check` requires the window to stay hidden until its first
  frame is drawn, grows it a step a frame, minimizes it for a
  second and restores it, and requires every frame's size to match the
  client area at the window's scale, the restored size to match, and no more
  than two frames while minimized. The lane runs it at 96 and at 144 DPI,
  which it sets in the prefix.
- `--clipboard-check` copies text through the scene's pasteboard and
  requires another application to read it with CRLF line endings, then
  copies text as another application does and requires the pasteboard to
  read it with LF;
- `--recovery-check` loses the graphics device twice, the second time after
  a resize, and requires the display to accept new frames after each;
- `--composition-check` focuses the fixture's text field, composes text
  through the window's input context as an input method does, and requires
  the field to show it as marked text and then hold it once committed;
- `--accessibility-check` reads the window from another thread through
  UI Automation, as a screen reader does: it walks the tree to the text
  field by control type and to the button by name, and requires the
  button's bounding rectangle where the button shows, at 96 and 144 DPI.
  Wine's client wraps no control pattern and evaluates property conditions
  only for Boolean and integer-array properties, so patterns and actions
  are judged by the projection's tests alone;
- `--drop-check` puts text on the clipboard and drags the clipboard's data
  object onto the fixture's drop zone with `DoDragDrop` from another
  thread, and requires the zone to receive it with LF line endings;
- `--scroll-check` turns the wheel two detents over the fixture's scroll
  view through the system's input queue, with the pointer moved there
  without a move message, and requires the content to move two line
  distances;
- `--appearance-check` starts in a prefix whose user chose dark
  applications and an orange accent, requires the scene to show both, then
  sets the user's choice to light, sends `WM_SETTINGCHANGE` as Windows does,
  and requires the scene to follow.

A run names the user settings its prefix starts with.

`collider proton EXECUTABLE [-- ARGUMENTS...]` builds any Windows
executable the checkout declares and runs it in the same sandbox on the
developer's own X display, at `--dpi` when given.

Key compilation by the actual builder tools, target triple, SDK and
imported inputs. Key execution separately by artifact and runner inputs.
Changing Proton must rerun compatible tests without relinking. Changing a
Windows target library must leave Linux applications, Android and host
generators reusable. Compare Collider plans, resolved keys and run records.
Keep the two producers' outputs distinct even when their behavior agrees.

Report the highest passing workload for each combination. Record a failed
operation and its reproducer. Retry when its toolchain, dependency or
runtime changes. Keep unproven combinations out of supported workflows.

## Phase 1 — Add the Windows build role

Collider builds, runs, and tests on Windows:

- **Role.** `collider/roles.json` declares `windows-x86_64`: the Windows
  build, and the version and SHA-256 digest of the Swift toolchain, the C++
  toolset and the Windows SDK. Each is part of the keys of the tasks that name
  it, as Xcode's build and Linux's package versions are. The swift.org
  installer is pinned beside the other upstream archives.
- **Toolchain trees.** A digest covers what an action reads: the Swift
  toolchain, runtime and SDK, the toolset's headers and x64 libraries, and the
  Windows SDK's. Clang and LLD build every product, so no program of
  Microsoft's is among them. The trees stay where the host's license put them
  and nothing copies them to a store. A toolset serviced under an unchanged
  version changes its digest and is caught. The account keeps each digest
  until a file's size or time changes.
- **Host check.** Collider finds the toolset by its version in any edition of
  Visual Studio. A machine that matches is a producer; one that differs keys
  what it builds by what it has and keeps the results local, and a machine
  without a tree fails with what it lacks.
- **Environment.** An action's environment is exactly what its recipe
  declares. `INCLUDE`, `LIB` and `PATH` name the declared trees, and nothing
  comes from a developer prompt, the registry or the account.
- **Isolation.** Every compile, link, package and isolated test action runs
  in an ordinary AppContainer, the counterpart of the Linux role's root and
  the macOS role's profile. It has no capabilities, so no network. It reads
  the declared trees, sources and products, and writes its own scratch and
  output directories. A recipe that reads something undeclared fails. On
  `windows-2025-vs2026` this container compiles, links and runs C, C++, Swift
  with Foundation, and Swift's C++ interoperability. It needs the following:
  - Permission to list the drive root and each directory above a declared
    tree. LLVM's tools expand their own path at startup and stop without it.
  - Access to the mount manager device, without which Windows gives no drive
    path for an open file, and to the null device. Only an administrator can
    grant either, and Windows forgets both when it restarts.
  - The Windows SDK and toolset passed to `swiftc` by root and version.
    Without them it does not find the C runtime's modules in a declared tree.
  - Debug information in the objects, with `/Z7`. `cl /Zi` writes it through a
    server process that the container does not reach.
  - A `LOCALAPPDATA` of the action's own. Windows puts the container's
    temporary directory under it, whatever `TEMP` says.

  Windows names no file to a container on some drives. Measured on the hosted
  machines whose work drive is a local NVMe disk with removal policy 2, where
  Windows expects the disk to be removed: the mount manager refuses, whatever
  access the volume grants and with the removable storage capability. The boot
  drive is exempt. The driver of `swiftc` then stops at an illegal
  instruction and prints nothing. A failed action asks whether its drives are
  among these and says so. Keep the checkout on a drive that is not.

  A path's access list names a capability derived from the path, and an action
  holds the capabilities of the paths it declares. A tree is therefore opened
  once, not for each action.

  Windows opens a program for whoever starts it, which is Collider, outside
  the container, so no access list keeps an action from starting one. Collider
  refuses a program that the action does not declare and Windows does not own.

  Every AppContainer reads Program Files, a less-privileged one included, so
  an action on a developer's machine can read an undeclared file there by its
  full path. The reproduction job removes that access first. Never do it on a
  developer's machine, whose installed applications rely on it.

  A less-privileged AppContainer adds nothing here: the driver of `swiftc`
  opens a local socket pair to run several jobs, which that container allows
  only with a network capability.
- **Reproduction.** Outputs hold no clock, checkout path or account name:
  deterministic COFF and PE timestamps, mapped source prefixes and relative
  PDB names. Native CodeView records use `C:\Swift` for the Swift tree.
  Clang records a stable object name and omits its absolute invocation.
  A program of Swift with Foundation and C++ over the standard
  library comes out the same, objects and executable, from two directories.
  The relocation probe reproduced the native frameworks, interface checks
  and tests from another checkout with a different Swift root.
- **Setup.** `collider setup` reports what differs from the role, and
  `--install` runs the pinned Swift installer after verifying it. The Visual
  Studio installer adds the other two trees, under the host's license.
  [Relocation qualification](../../collider/collider-build-qualification.md#independence-fixtures)
  verified the same role and products with Swift 6.4.4 extracted
  independently, without running the installer.
- **Fixture.** `test.fixture.windows-x86_64` builds
  `integration-tests/windows-toolchain` and runs its Swift Testing tests, each
  step in the container: C++ over the standard library, Swift and C++ calling
  each other, Foundation and Swift concurrency. It passes on
  `windows-2025-vs2026` and resolves from the cache when nothing changed.
  It runs under the MSVC standard library's hardened preconditions, in Swift
  and C++ alike, and a test proves they stop the program at an index out of
  range. Neither sanitizer joins them. Swift 6.4.4 has none on Windows, and
  Clang's AddressSanitizer there reads a caught C++ exception from the wrong
  place in the frame, whatever the frame's layout. Rules from the fixture:
  - The container's environment names the toolset and the SDK as a developer
    prompt does. `swiftc` passes its own flags for them to no compiler that it
    starts to build a module from its interface, such as `Testing`.
  - A Swift module that C++ calls has another name than its types. The
    generated header does not compile in Clang when a class shares it.
- **Launcher.** `tools/collider.ps1` does what the shell launcher does: it
  installs the pinned Go when the host has none, builds Collider through Go's
  cache and runs it. It needs only the Windows PowerShell every Windows has.
  Windows does not replace a running program, so each build runs from a copy
  named by its content. `collider setup --install` puts `collider.cmd` in
  `~/.local/bin`, which finds the checkout at or above the working directory.
  The command interpreter reads `|`, `%` and quotes in what it is given, so
  pass such an argument to `tools/collider.ps1` itself.
- **CI.** The role is a hosted one like the others: its own check, build and
  reproduction jobs, which run when its tasks have work. A runner installs the
  pinned Swift toolchain when a task executes. A host without the role's
  toolchains derives the declared keys, so it fetches what CI built. The build
  jobs use a checkout on the system drive, for the reason above. A task any
  role can run never falls to this one.

  Closing both Program Files directories to containers takes five to eleven
  minutes on a hosted runner, so the `windows-role` action does it in the
  reproduction job, which every release waits for, and not in each build. It
  reads a file there from a container before and after. The directories that
  Windows itself keeps there, such as Common Files and Reference Assemblies,
  name containers in their own access lists and stay open. No release reads a
  Windows product yet, so the job has no work until the SDK holds one.
- **Declarations.** Select Windows imports, headers and C modules by the
  output target on both builders. Select tools by the machine running them.

Gate: the `collider` check passes on a GitHub-hosted Windows runner; a
fixture package with a C++ target over the MSVC STL, Swift/C++
interoperability in both directions, and a Swift macro in its graph builds in
the AppContainer, where reads of an undeclared Program Files tool, the
account's files and the network all fail, and reproduces byte for byte from a
second checkout path; its tests pass under the MSVC standard library's
hardened checks, as `test.fixture.windows-x86_64` in protected-main
CI; and under Proton on the Linux workstation the Windows Collider fetches
that task's product unchanged, and builds it under a key of its own when a
source changes.

### Cross-compile the first Swift program

Start with a Swift executable using NucleusInput and a deterministic
result. Run the Windows-built fixture through Proton independently of
the cross-build. On Linux target `x86_64-unknown-windows-msvc` with the
matching Swift compiler, Windows standard library, runtime, module maps,
Clang resources, MSVC STL, CRT, Windows SDK headers and import libraries.
Use Linux-hosted Clang and LLD. Verify permitted acquisition and use of
each SDK input before provisioning it. Keep restricted material out of
the repository and shared product store. If required inputs cannot be
provisioned, document the blocker and continue with fetched binaries.

Inspect PE architecture, imports and packaged runtime dependencies.
Execute the Linux output on a hosted Windows runner and through Proton. Repeat
with Foundation, async work and the bidirectional C++ fixture above.
Pass owned values and callbacks across the DLL boundary and verify
destruction with the matching allocator. Require matching observable
results and clean shutdown. Compiler recognition of the triple alone
does not establish a usable SDK.

## Phase 2 — Build Skia for Windows

Enable the shared Swift Vulkan binding on this target. Generate protected
Win32 declarations from the same registry and import the matching platform
header only on Windows. Run [binding qualification](../../graphics/swift-vulkan-qualification.md)
against the Windows ABI and loader before using the offscreen backend.
Keep surface and handle transfer policy with the Win32 adapter.

The Vulkan configuration of the [Windows Skia prebuilt](../../collider/collider-architecture.md#skia-build-configurations)
builds Skia for `target_os="win"` with
`clang-cl` and the MSVC toolset, from the same pinned checkout and the same
recipe as the other roles, with Graphite on Vulkan and the DirectWrite font
manager, and without fontconfig and FreeType. Export the headers and
archives for that resolved configuration. The Windows font
integration supplies the text backend with a font manager created by
`SkFontMgr_New_DirectWrite`. The Skia bridge links the archives on Windows
as it does on Linux.

Gate: the Skia tests that need no GPU pass on the GitHub-hosted runner, and
under Proton the Graphite tests and the offscreen Vulkan golden tests pass and
match the Linux geometry golden images.

`skia.prebuilt.windows-x86_64` builds on the native role, in the root of an
action that shows the role's trees. GN takes the Swift toolchain's `usr` as
`clang_win`, so the toolchain's `clang-cl` and `lld-link` compile and archive
it, and the C++ toolset and Windows SDK by their declared versions. Windows
GN is pinned beside the Linux and macOS ones. The root is an AppContainer,
which may create a named pipe only below `\\.\pipe\LOCAL\`, and Ninja's
releases name theirs elsewhere, so the same `clang-cl` first compiles
Nucleus's Ninja fork from the `third-party/ninja` gitlink. The build's one
script, the copy of ICU's data, runs on a pinned embeddable Python, since a
Windows action's root holds none. A Linux host keys the task on the
declared trees and fetches the product CI published; it builds no Windows
Skia of its own.

Extend the Linux build to the DirectWrite bridge and Vulkan bindings. Use a fetched reference archive to isolate link
failures from archive production. Run CPU drawing and font fixtures first,
then compare offscreen Vulkan geometry through each available path.
Record explicitly when a build still needs a Windows-produced input.

## Phase 3 — Add Win32 swapchain presentation to the Vulkan backend

Move presentation in dependency order. First separate the UI's publication
from the device and give each HWND a revocable generation. This makes it
safe to hold a scene while the UI changes the window. Next give one render
thread the device, swapchains and refresh timers. Send the latest target
back to each window and sample retained animations while UI delivery is
pending. Retire the swapchain before releasing the HWND on its owning thread.
Finally withhold UI frames under Proton and require further submissions
from one publication, then resize, minimize, restore and close.

Connect a minimal `PlatformAppHost` to a Win32 presenter in the Windows
platform tree. The presenter supplies the Win32 requirements, creates the
surface from an `HWND` and qualifies the queue against that surface. Reuse
the Vulkan device selection algorithm and the swapchain operations Android
uses. Keep Windows handles and pacing out of both shared implementations.

Vendor drivers implement the swapchain with DXGI flip-model presentation.
Recreate the swapchain on resize and DPI change. Present with FIFO by
default and mailbox where frame pacing selects it. Pace frames with
`DCompositionWaitForCompositorClock`.

Gate on the presentation contract tests under Proton.
Use the shared selection algorithm unchanged with the Win32 requirements.
Keep Android surface, DMA-BUF, DRM syncobj and GBM implementations out
of the Windows build. A Win32 presenter edit must leave
the Linux and Android products reusable. Under Proton the Swift sample
resizes live, changes DPI, minimizes, restores and tears down.

On the Linux-built fixture the [Proton lane](#linux-development-checks)
checks [independent UI and render stalls](../../graphics/application-render-qualification.md#platform-adapters),
resize on each frame, minimize, restore and teardown at a scale
of 1 and 1.5, and a minimized window renders nothing. Three checks remain
unavailable under Proton: a DPI change while running, since Wine gives
every monitor the prefix's one DPI; rendering inside the modal size-move
loop of a drag, which Wine without a window manager never enters; and
compositor-clock pacing, which the host replaces with a waitable timer at
the monitor's refresh until `DCompositionWaitForCompositorClock` replaces
it.

For the Linux loop, first open, resize and destroy an `HWND` through
Proton without a GPU. Then enumerate Win32 surface and device support,
exercise the required external memory and semaphore operations and present
a known frame. Verify resize, minimize, restore and teardown. Capture the
first unsupported call or extension separately from a rendering mismatch.
Repeat with the Linux-built sample and a visible application edit.

## Phase 4 — Complete the Win32 platform host

Status: complete.

Extend the same `NucleusWindowsHost` with desktop services.

- **Run loop.** `run()` owns the message loop. Service Swift main queue
  wakeups, Win32 messages and frame targets on the window thread.
  Keep GPU completion and retirement on the render thread.
  The [panel experiment](../../graphics/native-render-qualification.md#windows-swift-transfer-panel)
  checked scripted input, main-actor suspension and cancellation on quit
  with private Dispatch entry points. Establish a supported integration
  boundary and verify progress during live resize, continuous input,
  GPU waits and shutdown. Reserve `dispatch_main()` for console programs.
- **Windows.** Each scene is a per-monitor-v2 DPI-aware `HWND`.
- **Input.** Touch and pen arrive through `WM_POINTER`. Each contact is
  one NucleusUI sequence named by its pointer identifier; a pen carries its
  pressure, its barrel button as the right button and its eraser as the
  eraser tool. The mouse keeps its own messages: taking it through
  `WM_POINTER` needs `EnableMouseInPointer`, which Wine does not honor, and
  one path serves both. Wine implements no touch injection, so the
  translation tests on the hosted runner judge touch and pen. A precision
  touchpad scrolls through the wheel messages its driver sends, in
  fractions of a detent with the driver's own inertia. DirectManipulation,
  which would add gesture phases, momentum and pinch, is deferred future
  work. Wine implements it as a stub and the hosted runner has no
  touchpad, so its check runs on the hosted runner without a GPU: a hidden
  window hands a synthetic touch device's contacts, injected with
  `InjectSyntheticPointerInput`, to the viewport a touchpad's
  `DM_POINTERHITTEST` contacts reach, and requires the scroll events'
  phases and momentum. The translation from viewport status and content
  transform to events stays pure and tested beside the others.
- **Text input.** An IMM32 adapter over the platform-neutral editor maps
  composition to preedit and the result string to commit, with the same
  semantics as the text-input-v3 adapter, and places the candidate window
  at the caret. The window holds an input context only while a text client
  is focused, keeps the input method's own composition window hidden, and
  passes no key the input method consumed (`VK_PROCESSKEY`) to the client.
- **Accessibility.** A UI Automation fragment-provider projection consumes
  `AccessibilityTreeSnapshot` and `AccessibilityTreeUpdate`. Secure content is
  redacted before projection. The window's node is the fragment root its
  HWND hosts on `WM_GETOBJECT`; every node below it is a server-side
  fragment that answers from the snapshot the window last published, under
  a lock, from whichever thread UI Automation calls on. Actions reach the
  main actor without the provider waiting for them. A role chooses the
  control type, and a node's actions and state choose its Invoke, Toggle,
  Value, RangeValue and ExpandCollapse patterns. The window publishes its
  tree when a client first reads it and every frame while clients listen,
  and raises focus changes.
- **Clipboard and drag and drop.** Each window registers an OLE drop target,
  so a drag from another application becomes an external drag in the
  scene. The host initializes OLE on its thread, whose window procedures
  OLE then calls. The data object lives only for the call that passes it:
  the target names the drag's content types when it enters, Unicode text
  as UTF-8 plain text, files as a `text/uri-list` of file URIs, and any
  format registered under a content type's name as that type, and reads
  the proposed type's bytes when it drops. Control asks for a copy, Shift
  for a move and both for a link. A drag leaving a scene for another
  application waits, as on Linux, for the scene to start platform drags
  from its gestures. The UI Automation providers and the drop target
  implement their COM interfaces through the tables
  [`WindowsUI`](../../../bindings/windows/README.md) generates, and the
  fixture drives them through its generated client owners.
- **Menus.** A native menu bar waits for a scene command vocabulary that
  every platform's menus share; none exists yet, and the macOS host builds
  only its Quit item. Context menus already render inside the scene.
- **Cursor and appearance.** Cursor shapes, dark mode, and the accent color
  come from the system. `WindowsTranslation` maps each NucleusUI cursor to a
  system cursor, shown on `WM_SETCURSOR`, and the user's light or dark
  choice, accent, high contrast, animation, transparency and text size to
  the `SystemColorScheme` the macOS host also derives. The host reads them
  again on `WM_SETTINGCHANGE` and darkens the title bar with the scheme.
  The clipboard writes and reads `CF_UNICODETEXT` with CRLF line endings,
  owned by the host's message-only window.

On Windows the `Nucleus` umbrella resolves this host as the default for
`App.main()`.

Gate evidence: the input, touch and pen, composition, accessibility and
drag translators pass their tests on the GitHub-hosted runner. The Proton
lane passes its press, presentation, clipboard, composition,
accessibility, drop, scroll, appearance and retained-scene runs on the
RTX 4090, at 96 and 144 DPI where scale matters. The scroll run found the
host scrolling where the pointer had last moved rather than where it was.
Native menus wait for a scene command vocabulary that every platform
shares, and DirectManipulation touchpad gestures for the check the input
bullet names.

## Phase 5 — Ship the Windows SDK slice

The [Swift SDK](../../distribution/swift-sdk-distribution.md) gains a Windows slice beside
the macOS and Linux ones. It follows [graphics Phase 3](../../graphics/graphics-backend-architecture-plan.md#phase-3--select-a-path-at-launch),
so it carries the Vulkan and D3D12 paths in one Skia build and an
application selects one at launch:

- Select the Windows slice by destination. The manifest runs on the
  builder, so a host `#if os(Windows)` alone cannot select a Linux
  cross-build. Package it as [Phase 5 of the prebuilt SDK plan](../../distribution/prebuilt-swift-sdk-plan.md#phase-5--add-the-windows-archive)
  describes: one XCFramework holding Nucleus and Skia, for the dynamic
  Swift runtime.
- `sdk.slice.windows` builds it, and
  a delivery's `sdk.release` joins the qualified packages. The rule that one
  path holds the same bytes in every slice is unchanged.
- `sdk.consumer.windows-x86_64` builds and runs the consumer fixture against
  the Windows slice alone, and `sdk.release-check.windows-x86_64` checks that
  slice in the release.

Gate: on a GitHub-hosted Windows runner the consumer fixture builds against
the published Windows slice and runs its GPU-free tests. On Linux build the
same external consumer for Linux and Windows. Check the selected modules,
runtime DLLs and assets and run the Windows result through the development
checks before claiming SDK cross-compilation support. Under Proton on the
development GPU, the consumer launches on each path by forced selection
and by automatic selection.

## Phase 6 — Run NitroUI on Windows

The Windows role builds Hermes, as the
[Hermes runtime plan](../../frameworks/nitro-ui/hermes-runtime-plan.md)'s Windows phase describes, and
Nitro and Worklets with `clang-cl` against the MSVC STL for Windows x86_64.
Run the [NitroUI platform](../../frameworks/nitro-ui/nitro-ui-platform-plan.md)
with [native Swift layout](../../frameworks/ui/native-layout-plan.md) in
`NucleusWindowsHost`.

Gate: the NitroUI platform tests that need no GPU pass on the GitHub-hosted
runner, and the NitroUI test applications run under Proton.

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
