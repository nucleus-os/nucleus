# Linux to Windows Swift experiment

Run from the worktree's `collider/` directory with `NUCLEUS_PROTON_DIR`
set to the absolute path of the Proton installation containing `proton`
and `version`. Omitting it skips execution of the Windows binaries.

```sh
NUCLEUS_WINDOWS_PROBE=1 collider --go-tool test -count=1 -v ./internal/fixture -run TestWindowsProbe
```

The opt-in test invokes host tools directly inside a Go fixture. It has
no Collider product, acquisition task or CI role. The local SDK lives
under the ignored worktree directory `.nucleus/windows/`.

## Provisioning record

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

CPU topology alone does not guarantee progress. With it mounted, both
`Foundation` and the Foundation-free `AsyncControl` have timed out
before the detached task's first marker. Proton logged a circular wait
between ntdll's `loader_section` and `fls_section`. Earlier Foundation
runs completed. Compare the same binaries on native Windows and a
separately pinned Proton build before attributing this to Swift or
the target OS. Reproduce with the desktop probe environment above and
`-run '^TestWindowsProbe$/^(AsyncControl|Foundation)$'`.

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

Use Ninja, CMake and LLVM 21 with the two 6.4.3 release archives
extracted under `.nucleus/windows`. Preserve their top-level directories
and apply [the local changes](games-runtime.patch) there with one leading
path component stripped. The current worktree already has those changes.
The SHA-256 values below identify the downloaded archives.

| Archive | SHA-256 |
| --- | --- |
| [Swift](https://codeload.github.com/swiftlang/swift/tar.gz/refs/tags/swift-6.4.3-RELEASE) | `bb81b230b21c408b5dd9aae46063961a129c7fbf1b68e844fef4f1871c96a5f2` |
| [Dispatch](https://codeload.github.com/swiftlang/swift-corelibs-libdispatch/tar.gz/refs/tags/swift-6.4.3-RELEASE) | `87c3778dd2b3c9278a650bdaaf9ae42e5d85ef4d6c8bda70fb446a0a1c8f2b30` |

Set `NUCLEUS_PROTON_DIR` for execution. Check that all three Proton
subtests run. Use the following from `collider/`.

```sh
NUCLEUS_WINDOWS_PROBE=1 NUCLEUS_GAMES_PROBE=1 collider --go-tool test -count=1 -v ./internal/fixture -run '^TestWindowsProbe$/^Games$/^(Partition|BuildDispatch|SwiftSource|CorePort|CoreBehavior|AsyncPort|DispatchPort|Scheduling)$'
```

BuildDispatch builds static Dispatch and BlocksRuntime from source and
checks undefined symbols for the 18 exclusions and common dynamic lookup
entry points. SwiftSource runs the upstream Resync generator and builds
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

FullSource builds both archives and screens all four static archives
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

CoreBehavior and DispatchPort completed under Proton. A subsequent
source-mode DispatchPort run under Proton Experimental 11.0 (20261209)
timed out after `Async control started`, before `Worker running`. Thread
00e4 waited on `fls_section` held by 00e0 while 00e0 waited on
`loader_section` held by 00e4. This detached-task control uses no actor,
sleep, cancellation or graphics. Keep the failed run alongside the pass.

Scheduling passed
once and timed out twice with reciprocal waits in Wine's loader_section
and fls_section. The instrumented timeout printed the entry marker and
stalled before actor completion, ahead of the sleep and cancellation
checks. Keep scheduling qualification open. Run the saved executable on
native Windows before attributing the hang to Swift or changing clocks.

Compare stock and modified images on native Windows to
isolate intermittent Proton hangs. The GDK link, validation and device
gates above remain open.

## Scheduling controls

Run the same command with the final selector changed to
`^(ThreadPool|DispatchGroup)$`. Both C++ controls completed 32 callbacks
under Proton. ThreadPool uses the Windows pool directly. DispatchGroup
uses the source-built Dispatch global queue. Neither exercises Swift
tasks or actor isolation. A passing run does not exclude an intermittent
lock inversion. Keep the Swift scheduling timeout as a separate failure.

The partition check also compiles positive references to
`CommandLineToArgvW`, `SymFromAddr`, `SymInitialize`, `SymGetOptions` and
`SymSetOptions`. SDK 10.0.26100 exposes all five to games. Retain argument
handling and symbol lookup until an actual restricted link or validation
requires different platform services.

## D3D12 desktop experiment

Set `NUCLEUS_PROTON_DIR` and `NUCLEUS_TEST_DRM_RENDER_NODE` as for Vulkan.
Extract the [Linux DXC release](https://github.com/microsoft/DirectXShaderCompiler/releases/download/v1.10.2611/linux_dxc_2026_11_25.x86_x64.tar.gz)
under `.nucleus/windows/dxc-1.10.2611` after verifying archive SHA-256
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
The first queue waits on 2 before readback, signals 3 and waits on the
CPU before mapping. After verification it resets the allocator, copies
into the current flip-discard back buffer and restores the present state.
Require S_OK from Present and completion at 4.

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

The [pinned Graphite interfaces](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/include/gpu/graphite/)
expose Dawn, Metal and Vulkan. For UI, test [Dawn](https://dawn.googlesource.com/dawn/+/refs/heads/main/README.md)
on D3D12 with a real Graphite recording before deciding how to share
textures and synchronize queues. Keep host lifecycle, rendering backend
selection and GDK packaging independent. The direct D3D12 trial gives
no evidence yet for Graphite interop or console support.

## Graphite and Dawn cross-build controls

Under `.nucleus/windows/graphite-inputs` stage the following trees using
upstream paths. Use Skia `8545bf8ac90e133321053bad6cce3f8c33788984`
and its DEPS pin for Dawn `afdeef949122882257993ac2d154b64095949386`.

- `skia/include`, `skia/modules/skcms/skcms.h` and `skia/modules/skcms/src/skcms_public.h`
- `skia/.gn`, `skia/gn`, `skia/third_party/dawn` and Skia's `src` tree
- `dawn/generator`, `dawn/include`, `dawn/src/dawn/dawn.json` and `dawn/src/dawn/dawn_version.json`
- `dawn/src/dawn/common/Compiler.h` and `dawn/src/utils`
- `tools/gn` from the pinned Linux GN package in [Collider](../../../skia/tools.go)

Apply [the Skia experiment](graphics/skia-windows-llvm.patch) at the
Skia root with one path component stripped. Keep the upstream Dawn
sources unchanged. Use Linux LLVM 21, CMake, Ninja and Python 3 with
Jinja2. Set `NUCLEUS_PROTON_DIR` and require the nested Proton check.
Run from `collider/`.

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
`NUCLEUS_PROTON_DIR` and `NUCLEUS_TEST_DRM_RENDER_NODE` as for the direct
control. Enable only the designated RTX 4090. Require all nested Proton
checks to run. No native Windows machine or public SDK product is involved.

```sh
export NUCLEUS_WINDOWS_NATIVE=1
collider --go-tool test -count=1 -v ./internal/fixture -run '^TestWindowsNative$/^(Tools|Acquire|DXC)$'
for combined in 0 1; do
  NUCLEUS_WINDOWS_COMBINED=$combined nice -n 15 collider --go-tool test -timeout 2h -count=1 -v ./internal/fixture -run '^TestWindowsNative$/^(Build|Compile|Link|Execute)$' || break
done
```

Host acquisition uses Collider's GN and Ninja packages, Skia git export
and DEPS pins and the verified x64 Windows DXC release. The full source
export is separate from `graphite-inputs`. Reacquire after changing pins
or patches. Avoid restaging while either build reads that tree.
The [tool patch](graphics/skia-windows-llvm.patch) selects Linux LLVM
and the DLL CRT. The [Ninja patch](graphics/skia-ninja.patch) disables
unsupported module scanning, honors CMake parallelism and escapes SDK
paths in depfiles. The [Dawn patch](graphics/dawn-prebuilt.patch)
supplies the version and enables the dynamic DXC loader in this isolated
cross-build. Keep the patches local to the staged dependencies.

The two offline builds use `win-graphite-dxc` and
`win-graphite-dxc-vulkan` under the local Windows root. The latter adds
Skia Vulkan to one Skia archive. Dawn itself targets D3D12 in both.
Recheck `Build` alone without acquisition. Both Ninja invocations must
report no work. Compare the x64 CRT audit, generated version header,
archive members and PE imports after input changes.

[Launch.swift](graphics/Launch.swift) uses fixture-only arguments.
Test explicit selection, an unknown name, missing DXC, automatic
fallback and Vulkan preference on each image. The combined executable
must run Vulkan without loading D3D12. The choice is final once drawing
starts. Run each case in its own prefix with the same executable digest.
The caller passes no graphics handles across the language boundary.

Compare both paths with the [pixel and lifetime checks](../../../../../docs/graphics/native-render-qualification.md#windows-graphite-execution-under-proton).
The negative raw import deliberately loses a separate Dawn device at
this pin. Revisit the failure assertion if Dawn changes its validation.
The shared frame uses the current D3D12 device, checks import eligibility
and waits for the value Dawn returns. The direct control still uses
two D3D12 queues without Graphite. Leave the actor timeout independent.
