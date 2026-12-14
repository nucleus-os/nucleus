# Linux to Windows Swift experiment

Run from the worktree's `collider/` directory. Import Valve Proton
Experimental once from an absolute path to the restored Linux installation
(Steam app 1493710, public build 27263902, Experimental 11.0-20261209).
The [fixture](../../windows_proton_linux_test.go) copies the launcher,
Wine, default prefix, DXVK and VKD3D-Proton into
`.nucleus/windows-proton/<tree SHA-256>`. It excludes local settings,
locks and the Steam fixup timestamp. Inspect the new depot and update
the build and digest together when advancing Experimental.

```sh
NUCLEUS_WINDOWS_PROTON_SOURCE="/absolute/path/to/Proton - Experimental" collider --go-tool test -count=1 -v ./internal/fixture -run '^TestWindowsProton$'
```

Execution rechecks the cached tree on each lease and fails if it is
missing or changed. It needs neither Steam nor network access. Each
launch gets a disposable overlay and prefix. Linux system libraries,
Python, display tools and the GPU driver still come from the host.
Select only build steps to work without the runner.

```sh
NUCLEUS_WINDOWS_PROBE=1 collider --go-tool test -count=1 -v ./internal/fixture -run TestWindowsProbe
```

## Provisioning record

The opt-in Go fixture uses Collider acquisition and local incremental
builds. It has no public product or CI role. Keep the SDK, runtime and
comparison executables private. On Linux x86_64 use Swiftly with Swift
6.4.3, LLVM 21, CMake, Ninja, Python 3 with Jinja2, dpkg-deb, patch,
Bubblewrap and Xvfb. After accepting the Microsoft license, run from
`collider/`.

```sh
NUCLEUS_WINDOWS_PROVISION=1 XWIN_ACCEPT_LICENSE=1 collider --go-tool test -timeout 1h -count=1 -v ./internal/fixture -run '^TestWindowsProvision$'
```

[Provisioning](../../windows_provision_linux_test.go) stages
the SDK and patched sources under a temporary directory and renames it
to `.nucleus/windows-cross` after extraction. A repeat checks the expected
paths. Preserve the original `.nucleus/windows` comparison tree. Collider
verifies downloads by SHA-256. xwin uses a fixed package manifest and
its own payload cache. The extraction tools are pinned Ubuntu packages
unpacked locally. No host installation is required for them.

- Use Linux Swift 6.4.3, its Clang and LLD. Check the x64 Windows
  installer against the [WinGet manifest](https://github.com/microsoft/winget-pkgs/blob/master/manifests/s/Swift/Toolchain/6.4.3/Swift.Toolchain.installer.yaml).
  Resolve embedded CAB names using the Burn manifest. Extract
  `windows.msi` and `rtl.amd64.msi` with their external cabinets.
  Point `sdk` at the extracted `Windows.sdk` and put the DLLs in `runtime`.
- After license acceptance, use xwin 0.10.0 with the VS 17 release
  manifest, x86_64, SDK 10.0.26100, winsysroot layout and MS architecture
  names under `ms`. The observed MSVC directory was `14.44.17.14`.
- Use the Universal CRT Headers Libraries and Sources MSI from the
  manifest's `Win11SDK_10.0.26100` package. Verify it and its Media table
  cabinets against the same manifest. Point `crt` at the extracted
  `Windows Kits/10`. The standalone UCRT selected by xwin lacked
  `corecrt_math.h` and Clang warning macros needed by MSVC.
- Link Swift's original `usr/share` module maps for vcruntime, ucrt,
  winsdk_shared and winsdk_um as `module.modulemap` in the corresponding
  MSVC, matching CRT, shared and um include directories. Place
  `vcruntime.apinotes` beside the MSVC map. Add case aliases for
  `OCIdl.h`, `LZExpand.h` and `Imm32.lib` to the lowercase files.
- Emit COFF objects with Swift and link with `lld-link` explicitly.
  The Linux Swift driver selected gold for the executable. Use a separate
  NucleusInput DLL and its import library to exercise the module boundary.

## Execution evidence

Proton Experimental 11.0-20261209 runs with Xvfb, GLX enabled, the
host's Linux libraries and disposable prefixes. Initialize the prefix
with `getcompatpath` and use `runinprefix` to capture console output.
Require the final completion marker. Without read-only CPU topology
under `/sys/devices/system/cpu`, the async fixture exited zero after
the first JSON decode without reporting completion.

With CPU topology mounted, both desktop async fixtures still stalled
intermittently with the SDK's Dispatch DLL. The [scheduling controls](#scheduling-controls)
isolate the lock cycle. `Foundation` and `AsyncControl` now mount the
source-built desktop `dispatch.dll` and `BlocksRuntime.dll` beside the
executable. Compare all export names and ordinals with both SDK DLLs.
Keep the remaining runtime DLLs from the staged installation. The earlier
paired diagnosis replaced only Dispatch to isolate the change.

The Swift callback fixture passes a captured closure into a C++ DLL as
`std::function`, checks a heap-backed MSVC string returned by value and
observes the capture's release after clearing the callback. The Swift
WinSDK fixture checks window creation, client resize, minimize, restore
and destruction on the private display.

Enable the separate C++ Vulkan probe with `NUCLEUS_WINDOWS_VULKAN=1` and
`NUCLEUS_TEST_DRM_RENDER_NODE` set to the designated NVIDIA render node.
The test restricts device mounts and selects the NVIDIA ICD. With GLX
disabled, Proton raised an exception in the Unix call for
`vkGetPhysicalDeviceSurfaceSupportKHR`. Enable GLX and select Mesa EGL
only for Xvfb. The probe requires Vulkan 1.4 and the Win32 extensions,
submits a solid clear to a FIFO swapchain and checks presentation status.
It verifies a timeline semaphore signal and 64 KiB of shared data after
export and import through opaque Win32 handles in one process.

Set `NUCLEUS_WINDOWS_ARTIFACTS` to a fresh absolute output directory to
retain each executable and its fixture DLL alongside the run's logged
SHA-256 values. Use the same bytes with the matching Swift and MSVC
runtimes for a native Windows comparison. The control returns 37.
All other programs must return zero and emit their completion marker.

Native Windows execution, a generated Swift header consumed by C++,
pixel comparison, swapchain recreation and runtime packaging remain open.

## Games partition

Run from `collider/` with the same local SDK and `llvm-readobj-21`.
The first selection tests only the compiler and public SDK partition.
The second selection deliberately reports unresolved portability failures.

```sh
export NUCLEUS_WINDOWS_PROBE=1 NUCLEUS_GAMES_PROBE=1
collider --go-tool test -count=1 -v ./internal/fixture -run '^TestWindowsProbe$/^Games$/^(Partition|Input|Async|Callback)$'
collider --go-tool test -count=1 -v ./internal/fixture -run '^TestWindowsProbe$/^Games$/^(Static|StaticAsync|Runtime|Foundation|WinSDK)$'
```

The partition control compiles 18 known API references with desktop
headers and checks that each disappears under `WINAPI_FAMILY_GAMES`.
The Swift Clang importer and clang-cl receive the same partition.
NucleusInput, a detached task without Foundation and the C++ callback
compile to objects. Foundation and WinSDK hit an undefined `HMONITOR`
in the DXGI headers imported by Swift 6.4.3's WinSDK module.

The static probes use the matching static Swift modules and archives,
desktop system libraries and linker dead stripping. Neither writes
console output. The core image still imports three console APIs and
`SetUserObjectInformationA`. Async adds three timer APIs and two
wait-chain APIs. Recheck both images after adapting the runtime and
Dispatch. Check the actual imports even after a successful link.

`Runtime` follows the named imports of the saved desktop fixtures and
local DLLs under `.nucleus/windows/native-comparison` and `runtime`.
Populate the former with the desktop artifact option above. This check
covers known exclusions only. Dynamic lookup, ordinals, system DLLs and
other unlisted symbols still require the platform checks. The
[GDK link](https://learn.microsoft.com/en-us/gaming/gdk/docs/gdk-dev/intro/introduction)
with `/NODEFAULTLIB` and `xgameplatform.lib`, validation and device
execution are separate gates. Keep the desktop diagnostics out of them.

## Static runtime source experiment

Use Ninja, CMake and LLVM 21 with the two 6.4.3 release archives.
Provisioning stages Swift under `.nucleus/windows-cross` and applies
[the Swift changes](games-runtime.patch). Each Dispatch task acquires
the original release through Collider's download cache. It never reads
the old mutable Dispatch source or build directories.

| Archive | SHA-256 |
| --- | --- |
| [Swift](https://codeload.github.com/swiftlang/swift/tar.gz/refs/tags/swift-6.4.3-RELEASE) | `bb81b230b21c408b5dd9aae46063961a129c7fbf1b68e844fef4f1871c96a5f2` |
| [Dispatch](https://codeload.github.com/swiftlang/swift-corelibs-libdispatch/tar.gz/refs/tags/swift-6.4.3-RELEASE) | `87c3778dd2b3c9278a650bdaaf9ae42e5d85ef4d6c8bda70fb446a0a1c8f2b30` |

After provisioning, request each local task by its exact name.

```sh
collider plan dispatch.windows-x86_64.games dispatch.windows-x86_64.desktop
collider build dispatch.windows-x86_64.games dispatch.windows-x86_64.desktop
```

Both tasks apply the [main queue fix](../../../windispatch/main.patch)
to a fresh extraction. It keeps the original thread alive when a console
program calls `dispatch_main()`. Only the static task applies the
[games partition changes](../../../windispatch/games.patch) and defines
`WINAPI_FAMILY_GAMES`. That SDK header selection tests restricted Windows
APIs. It says nothing about whether an application is a game.
The desktop task builds DLLs and import libraries with desktop APIs.

Check that all three Proton subtests run. Use the following from `collider/`.

```sh
NUCLEUS_WINDOWS_PROBE=1 NUCLEUS_GAMES_PROBE=1 collider --go-tool test -count=1 -v ./internal/fixture -run '^TestWindowsProbe$/^Games$/^(Partition|BuildDispatch|SwiftSource|CorePort|CoreBehavior|AsyncPort|DispatchPort|Scheduling)$'
```

BuildDispatch resolves the static product and checks every member of
both libraries for x64, zero COFF timestamps and the DLL CRT. Check
undefined symbols for the 18 exclusions and common dynamic lookup entry
points. Run FullSource before linking graphics applications after a change.
SwiftSource runs the upstream Resync generator and builds
swiftThreading, swiftLLVMSupport, swiftRuntimeCore and swiftStdlibStubs.
The Windows CMake finder models Dispatch as a shared library. The local
[CMake package](dispatchConfig.cmake) supplies the static target, headers,
compile definition and BlocksRuntime dependency for this experiment.

By default the executables use temporary stock Swift archives with four core
objects replaced. Three come from SwiftSource. The probe compiles
Backtrace separately because standalone Core omits it. AsyncPort,
DispatchPort and Scheduling also replace the concurrency clock object
and link the source-built Dispatch libraries. Desktop system libraries
remain in use. The core and async controls flagged four and nine imports
respectively. Both modified images passed the 18-name screen.

CoreBehavior exercises ARC, weak references, generics, protocol casts and
thrown errors. DispatchPort checks a detached task. Scheduling checks 32
actor updates, a delayed wakeup and cancellation.

The games experiment leaves console encoding alone, treats standard
handles as noninteractive and omits the desktop timer-procedure exception
policy and wait-chain worker monitoring. Both clocks use the same
performance counter. Suspend semantics, timer precision under load,
worker saturation and crash handling remain open. Dispatch rejects
non-socket stream pipe writes in this experiment. Qualify file and pipe
behavior separately.

## Full source qualification

Use a single Ninja job for Swift Core and concurrency. Run from
`collider/` with the same Proton setup as above.

```sh
NUCLEUS_WINDOWS_PROBE=1 NUCLEUS_GAMES_PROBE=1 NUCLEUS_GAMES_SOURCE=1 nice -n 15 collider --go-tool test -count=1 -v ./internal/fixture -run '^TestWindowsProbe$/^Games$/^(FullSource|CorePort|CoreBehavior|AsyncPort|DispatchPort|Scheduling)$'
```

FullSource runs CMake without network access. It builds both archives and screens all four static archives
for the same excluded symbols and dynamic lookup calls. The source-mode executable tests check
the compiler's module loading diagnostics and omit the SDK's static
library directory from the link. The Windows SDK, MSVC, Swift startup
object and support modules still come from the provisioned toolchains.
These fixtures disable implicit string processing and use UCRT directly
for the diagnostic flushes. They exercise neither the Swift CRT overlay
library nor the string processing library.

Swift 6.4.3 compiled 260 Core sources and 78 concurrency sources for
Windows x64. All five source-mode images linked and passed the named
import check. The images still import desktop libraries including
Shell32 for CommandLineToArgvW and DbgHelp for symbol lookup. Check those
dependencies at the GDK gate.

CoreBehavior and DispatchPort completed under Proton. Before the main
queue change, another source-mode DispatchPort run under Proton
Experimental 11.0 (20261209) timed out after `Async control started`,
before `Worker running`. Thread
00e4 waited on `fls_section` held by 00e0 while 00e0 waited on
`loader_section` held by 00e4. This detached-task control uses no actor,
sleep, cancellation or graphics. Keep the failed run alongside the pass.

Scheduling originally passed once and timed out twice before actor
completion, ahead of sleep and cancellation. Preserve those executables.
Compare stock and modified images on native Windows. The GDK link,
validation and device gates above remain open.

## Scheduling controls

Run after provisioning and FullSource. Use fresh private prefixes and
require every nested Proton check to run. The static and desktop
fixtures use the same Dispatch main queue change.

```sh
NUCLEUS_WINDOWS_PROBE=1 NUCLEUS_GAMES_PROBE=1 NUCLEUS_GAMES_SOURCE=1 collider --go-tool test -count=5 -failfast -v ./internal/fixture -run '^TestWindowsProbe$/^Games$/^(DispatchMain|DispatchPort|Scheduling)$'
NUCLEUS_WINDOWS_PROBE=1 collider --go-tool test -count=3 -failfast -v ./internal/fixture -run '^TestWindowsProbe$/^(AsyncControl|Foundation)$'
```

[DispatchMain](DispatchMain.cpp) sends work to the global queue and
enters `dispatch_main()` without Swift. The worker enqueues a main queue
callback. Require all 32 successive callbacks to execute on the original
thread, including callbacks enqueued during a drain. This catches a
thread handoff even when the lock cycle does not occur. The Swift checks
require the detached result, all actor increments, the delayed wakeup,
cancellation and the Foundation JSON round trip.

To replay the original failures without rebuilding either Swift image,
use the preserved executables under
`.nucleus/windows-cross/scheduling/{Scheduling,DispatchPort}/static.exe`
in this worktree. The replay checks their hashes. A stalled image fails
the test.

```sh
NUCLEUS_WINDOWS_WATCH=stacks NUCLEUS_WINDOWS_SCHEDULING_REPLAY=1 collider --go-tool test -count=1 -timeout 4m -v ./internal/fixture -run '^TestWindowsSchedulingReplay$'
```

WineDbg's break-in thread also blocked on the loader lock. With
`NUCLEUS_WINDOWS_WATCH=stacks`, a [desktop parent](SchedulingStacks.cpp)
launches the child in the same disposable sandbox, waits eight seconds
and on timeout walks its threads with DbgHelp before failing. Use this
diagnostic separately from normal execution. Set `NUCLEUS_WINDOWS_ARTIFACTS`
to a fresh absolute directory on a single build to retain `probe.map`
with each static scheduling image. For saved images without a map,
verify identical code bytes and section layout before using a relink's
map. Resolve Wine offsets against the exact cached DLLs. See the
[stack evidence](../../../../../docs/graphics/native-render-qualification.md#windows-graphics-experiments).

In the earlier comparison the actor image (`026c6e151163`, SHA-256 prefix)
completed under Experimental and timed out under GE-Proton11-18.
The detached-task image (`be5a2b626c6f`) timed out under both. All
three logs showed reciprocal
Wine loader and fiber-local storage waits before the completion markers.
Retain each failure when later runs pass.

For the Windows worker controls change the static build's final selector to
`^(ThreadPool|DispatchGroup)$`. Both C++ controls completed 32 callbacks
under Proton. ThreadPool uses the Windows pool directly. DispatchGroup
uses the source-built Dispatch global queue. Neither exercises Swift
tasks, actor isolation or the main queue handoff.

The partition check also compiles positive references to
`CommandLineToArgvW`, `SymFromAddr`, `SymInitialize`, `SymGetOptions` and
`SymSetOptions`. SDK 10.0.26100 exposes all five to games. Retain argument
handling and symbol lookup until an actual restricted link or validation
requires different platform services.

## D3D12 desktop experiment

Set `NUCLEUS_TEST_DRM_RENDER_NODE` as for Vulkan.
Provisioning extracts the [Linux DXC release](https://github.com/microsoft/DirectXShaderCompiler/releases/download/v1.10.2611/linux_dxc_2026_11_25.x86_x64.tar.gz)
under `.nucleus/windows-cross/dxc-1.10.2611` after verifying archive SHA-256
`71ee050836a94a9086dd8dfae37c7aa82e7bec55743f4601c3c38d6fb648f005`.
Run from `collider/` and require the nested Proton test to pass.

```sh
NUCLEUS_WINDOWS_PROBE=1 NUCLEUS_GAMES_PROBE=1 NUCLEUS_WINDOWS_D3D12=1 collider --go-tool test -count=1 -v ./internal/fixture -run '^TestWindowsProbe$/^Games$/^D3D12$'
```

Swift uses the source-built Core and concurrency modules. A scalar C++
call passes the clear color to a desktop Windows adapter. The adapter
owns the COM objects, queue, allocator, fence and window. It requests
feature level 12_0, clears a 73 by 41 RGBA8 texture and draws a triangle
using the two DXC-compiled, DXV-validated stages in `Triangle.hlsl`.
Check all 2,993 pixels against an independent edge calculation after
a fenced copy to a readback buffer with 512-byte rows.
The producer signals a shared fence at 1. A second direct queue waits
on the reopened handle, overlays an 8 by 8 rectangle and signals 2.
The first queue waits on 2, copies to readback and the current
flip-discard back buffer, restores the present state, presents and
signals 3. Cycle two slots four times at each size. Each reuse advances
the three fence values by 3. Keep a producer fence and its import per
slot across resizes. Retire both slots at 12, 24 and 36 for the three
sizes. The optional copy diagnostic reaches 48. The Graphite panel
adds another 12 to each timeline. Wait for the previous
copy before resetting the allocator or reusing the target. Create new
command lists for a new size even when the fence value is nonzero.
Vary the clear color per frame.
Skip a zero-sized request, resize to 131 by 53, then restore 73 by 41.
The viewport stays fixed to match the shader. Require 24 successful
presents and check 103,432 pixels, including 768-byte padded rows.

For a focused copy diagnostic with no concurrent builds, set
`NUCLEUS_WINDOWS_COPY_TIMING=1` and run the direct test or the native
`Execute/D3D12` case below. The additional eight 1920 by 1080 frames
retain the small fixed triangle. The producer queue records timestamps
after drawing, after the overlay wait, after readback copy and after the
back buffer copy and transitions. The first interval includes submission
and scheduling delays. Present, CPU validation and timestamp resolution
fall outside these intervals. The first two frames initialize both slots.
The host clock separately covers draw submission and signal, overlay
handoff and copy submission. Graphite splits the middle interval into
access setup, recording, insertion, submission, end access and return
fence exchange. The fence detail reports previous slot release, export
or identity check, opening or retaining, and enqueueing the wait.
The detail intervals overlap the host totals. Print them after retirement.

For paired Graphite timestamps, run the native fixture from `collider/`
after building the selected configuration.

```sh
NUCLEUS_WINDOWS_NATIVE=1 NUCLEUS_WINDOWS_COPY_TIMING=graphite nice -n 15 collider --go-tool test -count=1 -v ./internal/fixture -run '^TestWindowsNative$/^Execute$/^D3D12$'
```

Only this diagnostic requests Dawn timestamp queries with quantization
disabled. Require eight `Graphite trace us` rows per generation. Each row
gives the generation, one-based frame, host handoff, Graphite elapsed GPU
time and producer handoff. The last three fields are microseconds. Keep
callback storage alive through context teardown and collect the results
at the existing drain. Exclude frames 1 and 2. Query resolution adds work
outside the Graphite timestamps. Keep these observations separate from
the original copy diagnostic.

The Linux CMake control builds the adapter with LLVM 21 as an MSVC ABI
archive and whole-links it into a C++ executable. Check both its imports
and the Swift executable that links the same archive. Only the Swift
executable runs in this test. The direct control uses the DLL CRT.

Proton Experimental 11.0 (20261209) passed on a shared RTX 4090 in
private Xvfb. The default runinprefix path loaded Wine's built-in
D3D12 and failed device creation with 0x80070057. Mount the bundled
VKD3D-Proton D3D12 libraries and DXVK DXGI read-only beside the probe
inside the sandbox and select them explicitly. Keep those libraries out
of native comparison exports. This checks API acceptance and offscreen
pixels. Display visibility, general shader support, performance and GDK
remain open. See [native render qualification](../../../../../docs/graphics/native-render-qualification.md#windows-graphics-experiments).

## Graphite and Dawn cross-build controls

Use Tools and Acquire from the device experiment below. Both controls
now use the full pinned source export. Keep the compile and dispatch
checks independent of creating a GPU device. Require the nested Proton
check. Run from `collider/`.

```sh
NUCLEUS_WINDOWS_PROBE=1 NUCLEUS_WINDOWS_GRAPHITE=1 collider --go-tool test -count=1 -v ./internal/fixture -run '^TestWindowsProbe$/^(GraphiteHeaders|DawnAction)$'
```

The fixture generates WebGPU headers and procedure code in a temporary
directory. DawnAction resolves Skia's Dawn GN action and feeds its
arguments to the actual CMake settings and archive helpers. A limited
CMake project builds Dawn's procedure dispatch and utility objects.
The control installs a counting callback, calls the WebGPU entry point
and resets dispatch. It never creates a GPU device.

GraphiteHeaders compiles the C++ consumer. Its Backend subtest compiles
the 15 pinned Dawn backend translation units and compares their WebGPU
references with the definitions in the procedure archive. With
`NUCLEUS_WINDOWS_ARTIFACTS` set, retain both archives under `Graphite/`.
`combined.lib` contains just the procedure control and its dependencies.

Keep these controls independent of the device trial below. A matching
symbol set cannot establish a working graphics implementation.

## Windows Graphite device and launch experiment

Use the source-built Swift runtime, Windows headers and libraries, Linux
DXC, Proton and private display environment above. Run from `collider/`
on the Linux host with Swiftly selecting Swift 6.4.3. Set
`NUCLEUS_TEST_DRM_RENDER_NODE` as for the direct
control. Enable only the designated RTX 4090. Require all nested Proton
checks to run. No native Windows machine or public SDK product is involved.

```sh
export NUCLEUS_WINDOWS_NATIVE=1
collider --go-tool test -count=1 -v ./internal/fixture -run '^TestWindowsNative$/^(Tools|Acquire|AcquireText|DXC)$'
for combined in 0 1; do
  NUCLEUS_WINDOWS_COMBINED=$combined nice -n 15 collider --go-tool test -timeout 2h -count=1 -v ./internal/fixture -run '^TestWindowsNative$/^(Build|UI|Compile|Swift|Link|Execute)$' || break
done
```

Host acquisition uses Collider's GN and Ninja packages, Skia git export
and DEPS pins and the verified x64 Windows DXC release. Reacquire after changing pins
or patches. For an existing export without ICU and HarfBuzz, run only
`AcquireText` to add them from the pinned DEPS. Avoid restaging while
either build reads that tree.
The [tool patch](graphics/skia-windows-llvm.patch) selects Linux LLVM
and the DLL CRT. The [Ninja patch](graphics/skia-ninja.patch) disables
unsupported module scanning, honors CMake parallelism and escapes SDK
paths in depfiles. The [Dawn patch](graphics/dawn-prebuilt.patch)
supplies the version and enables the dynamic DXC loader in this isolated
cross-build. Keep the patches local to the staged dependencies.

Offline builds use `skia-build-<key>` directories under the local root.
Link writes `app/d3d12.exe` and `app/d3d12.map` there. The Xvfb and KMS
checks use the same executable. Relink both packages after FullSource.
The [Dawn producer](../../windows_dawn_linux_test.go) leases
`dawn-products/<key>` through Collider's local cache. On a miss, run
the pinned Skia Dawn action in private scratch and retain only its
archive, generated include tree and digest. Check the digest on reuse.
The [consumer patch](graphics/skia-dawn-product.patch) mounts that
product read-only at `/dawn` for the Skia builds and removes their
dependency on the nested CMake action. The GN overlay applies only in
the consumer sandbox. Compile and link the application against the
same leased product.
Collider identity includes the Linux role, GN arguments, Skia and Dawn
pins, patches, manifest and tool digests. The combined configuration
adds Vulkan to the same Skia archive. Dawn targets D3D12 in both.
Application sources and packaged DXC DLLs remain downstream. These are
incremental worktree builds and assume unchanged staged sources and host
libraries. They do not publish artifacts to the shared product store.
Recheck `Build` alone without acquisition. Require the same Dawn key
and `built=false` for both configurations, distinct Skia keys, no
private `cmake_dawn` directory and no Ninja work on repeat. Compare
the x64 CRT audit, generated version header,
archive members and PE imports after input changes.

Compare the cached archive and generated headers with an independent
scratch build using the following test. The dependency sandbox mounts inputs
under `/windows` and the selected output directory at `/out`. It sets
`CL=/Brepro` for clang-cl so COFF members omit compilation times.

```sh
NUCLEUS_WINDOWS_NATIVE=1 collider --go-tool test -timeout 2h -count=1 -v ./internal/fixture -run '^TestWindowsDawnReproducibility$'
```

[Launch.swift](graphics/Launch.swift) uses fixture-only arguments.
Test explicit selection, an unknown name, missing DXC, automatic
fallback and Vulkan preference on each image. The combined executable
must run Vulkan without loading D3D12. The choice is final once drawing
starts. Run each case in its own prefix with the same executable digest.
The callback borrows a canvas only during the recording interval.

### Headless Nucleus presentation

After building both packages, run from `collider/` with the same Proton
directory and designated render node as above. The
[KMS harness](../../../../../docs/architecture/nucleus-runtime-architecture.md#the-harness)
requires the installed test seat. It never activates the physical seat.

```sh
for combined in 0 1; do
  export NUCLEUS_WINDOWS_COMBINED=$combined
  NUCLEUS_WINDOWS_NATIVE=1 collider --go-tool test -count=1 -v ./internal/fixture -run '^TestWindowsNative$/^Execute$/^D3D12$' || break
  NUCLEUS_WINDOWS_SESSION=1 collider --go-tool test -count=1 -v ./internal/fixture -run '^TestWindowsSession$' || break
done
```

Compare the two PE hashes per package. The [local runner](../../windows_session_linux_test.go)
selects only the KMS lane and gives the session a fresh exchange directory.
The [session test](../../../../../integration-tests/session/Tests/NucleusSessionTests/WindowsPanelTests.swift)
gets DISPLAY from a session client. The isolated Proton process receives
only that X11 socket. Keep its network namespace private and its GPU
bindings identical to the Xvfb control.

Require sixteen panel reports with zero errors and a successful Proton
exit. The last verified frame on each device writes tightly packed RGBA
rows and waits for capture acknowledgement before closing its window.
Run without copy timing so the producer's final red value is its starting
value plus 31. Check both captures against the
[presentation limits](../../../../../docs/graphics/native-render-qualification.md#windows-presentation-through-nucleus-xwayland).
Ordinary session runs skip the optional probe.

### Swift transfer panel

Build the UI modules before the launch consumer. A third test filter
such as `^D3D12$` also filters out the nested UI module builds, so use
that filter for execution alone. Compile
the complete [NucleusGraphics](../../../../../frameworks/graphics/Sources/NucleusGraphics)
Swift module for Windows with `-static`. Its linear gray check exercises
the Windows CRT power function. Compile the production
[PaintRasterizer](../../../../../core/swift/Sources/NucleusRenderer/render/PaintRasterizer.swift)
with the Swift launch consumer and import the existing Skia bridge.
Link [Drawing.cpp](../../../../../core/swift/Sources/NucleusSkiaGraphite/cxx/Drawing.cpp)
with the fixture's Dawn device and recorder. Inside each texture access
interval, lend the recorder and imported surface to Swift. Produce
offscreen paint textures with the same recorder and composite them
with [FramePlanRenderer](../../../../../core/swift/Sources/NucleusRenderer/render/Renderer.swift).
Never retain the imported surface beyond write access. Use the
bundled Roboto file through DirectWrite, with
`icudtl.dat` beside the executable. The desktop Swift modules import
Foundation and WinSDK. Keep the separate games partition checks.

Publish a retained NucleusUI tree with three labels, a toggle, a
progress indicator and an image badge. Use the application host bundle, render commit sink
and retained store. Post one right-arrow message to the private DXGI
window per available slot. Pump the Dispatch queue, Win32 messages and
worker events before Dawn write access. Require the Swift main actor to
resume on the window thread after sleeping. A redundant wake after frame
0 must leave the output idle. After both device generations, cancel a
suspended main-actor task on quit and drain its cancellation on that thread.
Run [PresentationWalk](../../../../../frameworks/rendering/Sources/NucleusFramePlanning/PresentationWalk.swift)
with the publisher's context and view root. Resolve the plan's paint
requests and retain their values and images through the corresponding slot fence.
Keep one panel recorder and transparent output accumulator per device.
Repair the accumulator with the frame driver's damage plan and blend its
snapshot over the producer texture. Require 8, 2, 1, 1, 2, 0, 1 and 2
paint rasterizations per device. Check that displaced handles stop resolving.
Require stable layer identities and three live text handles.
Repeat each publication unchanged and check that it skips the subtree
without committing or registering paint.

Upload a 16 by 8 BGRA image with four padding bytes per row. Replace
its pixels under one handle on zero-based frames 4 and 6. Change only
the indicator's local drawing on frames 1, 3, 4 and 7. Require partial
badge paint on frames 1, 3 and 7. On frame 4 check that the small local
damage survives publication and that the image change forces a full
badge repaint. Frame 6 must refresh the image on worker completion with
no tree change or new paint registration. Require full output repair
only on frames 0, 4 and 6. Use a frame serial independent of tree revision.

After the small triangle batches and any optional copy diagnostic, resize
to 384 by 224. Draw the panel in the same Graphite recording as the blend
control. Retire eight frames per generation. Check the left 80 columns
against the triangle and blend equations. Check the rest against the
independent geometry and CPU text reference in [Native.cpp](graphics/Native.cpp).
Accept a recording only after a successful Present and fence signal.
Require eight ordered record, acceptance and retirement callbacks per device, release of the Swift
capture on return, eight panel rows with zero errors per generation, fence values
of 48 (60 with copy timing), both timeline releases and device recovery.
Keep edge deviations visible. The [qualification record](../../../../../docs/graphics/native-render-qualification.md#windows-swift-transfer-panel)
defines the local comparison limits. Invalidate the publisher after
retirement. Check that no retained layers, paint registrations or text
handles survive teardown. Check that an older retirement keeps the next
frame dirty even across two submissions with the same tree revision.
Only the latest retirement clears it. Drain and evict
the cache before destroying the device, including on verification failure.
Check for an empty registry and a cold start on the replacement device.
Retire the old upload and accumulator snapshot with the slot. Clear
image residency and output revisions before reusing the output ID.
Use the production decode queue with the raw decoder and a Win32 wake
event. Hold one worker inside a decode, cancel it and a pending job, then
verify both terminal results and rejection after shutdown. For the panel,
wait for each decode before shared access. Drain the prior retry after
replacement on frame 4 and require no invalidation from that stale result.
Check upload generations 1, 3 and 4 per device. Join the worker before
dropping the recorder. The fixture uses unit-scale SDR paint. Encoded
images, continuous window scheduling and effects remain outside this trial.

Compare both paths with the [pixel and lifetime checks](../../../../../docs/graphics/native-render-qualification.md#windows-graphite-execution-under-proton).
The negative raw import deliberately loses a separate Dawn device at
this pin. Revisit the failure assertion if Dawn changes its validation.
The shared frame checks import eligibility and waits for the value
Dawn returns. Keep the opened native fence with its WebGPU owner for one
device generation. Reopen when the returned object changes. Require one
open per generation at this pin, including the replacement after forced
loss. Keep each slot's references through retirement. The direct control uses
two D3D12 queues without Graphite. Leave the actor timeout independent.

### Diagnosing a stalled D3D12 launch

Set `NUCLEUS_WINDOWS_WATCH=1` on the native `Execute/D3D12` test to
collect WineDbg stacks if the process still runs after eight seconds.
Use a fresh private prefix for each attempt. The watcher looks up
`probe.exe` inside that prefix, attaches, runs `bt all` and detaches.
Use the thread entries for the attached process. WineDbg can also warn
that it cannot attach to other Wine processes while debugging the probe.
Keep the one-minute test deadline and retain failed logs. Debugger
attachment can change timing. Keep this separate from measurements.

Match the executable digest before interpreting the Windows return
addresses against `d3d12.map` in the same build directory. For a Unix
stack, capture all threads of the isolated probe with GDB and use the
process root as the sysroot to resolve the Proton libraries. Distinguish
the last checked frame, producer import release, native fence release,
timeline teardown and the generation marker after the Graphite drain.
See the [teardown evidence](../../../../../docs/graphics/native-render-qualification.md#windows-producer-fence-teardown).
