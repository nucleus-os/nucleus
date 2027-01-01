# Linux to Windows Swift experiment

Run from the worktree's `collider/` directory. Import Valve Proton
Experimental once from an absolute path to the restored Linux installation
(Steam app 1493710, public build 27263902, Experimental 11.0-20261209).
The [fixture](../../windows_proton_linux_test.go) copies the launcher,
Wine, default prefix, DXVK and VKD3D-Proton into
`.bitmeadow/windows-proton/<tree SHA-256>`. It excludes local settings,
locks and the Steam fixup timestamp. Inspect the new depot and update
the build and digest together when advancing Experimental.

```sh
BITMEADOW_WINDOWS_PROTON_SOURCE="/absolute/path/to/Proton - Experimental" collider --go-tool test -count=1 -v ./internal/fixture -run '^TestWindowsProton$'
```

Execution rechecks the cached tree on each lease and fails if it is
missing or changed. It needs neither Steam nor network access. Each
launch gets a disposable overlay and prefix. Linux system libraries,
Python, display tools and the GPU driver still come from the host.
Select only build steps to work without the runner.

```sh
BITMEADOW_WINDOWS_PROBE=1 collider --go-tool test -count=1 -v ./internal/fixture -run TestWindowsProbe
```

## Provisioning record

The opt-in Go fixture uses Collider acquisition and local incremental
builds. It has no public product or CI role. Keep the SDK, runtime and
comparison executables private. On Linux x86_64 use Swiftly with Swift
6.4.4, LLVM 21, dpkg-deb, Bubblewrap and Xvfb. After accepting the
Microsoft license, run from `collider/`.

```sh
BITMEADOW_WINDOWS_PROVISION=1 XWIN_ACCEPT_LICENSE=1 collider --go-tool test -timeout 1h -count=1 -v ./internal/fixture -run '^TestWindowsProvision$'
```

[Provisioning](../../windows_provision_linux_test.go) stages
the SDK under a temporary directory and renames it to
`.bitmeadow/windows-cross` after extraction. A repeat checks the expected
paths. Collider verifies downloads by SHA-256. xwin uses a fixed package
manifest and its own payload cache. The extraction tools are pinned Ubuntu
packages unpacked locally. No host installation is required for them.

- Use Linux Swift 6.4.4, its Clang and LLD. Check the x64 Windows
  installer against the [WinGet manifest](https://github.com/microsoft/winget-pkgs/blob/master/manifests/s/Swift/Toolchain/6.4.4/Swift.Toolchain.installer.yaml).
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
  BitmeadowInput DLL and its import library to exercise the module boundary.

## Execution evidence

Proton Experimental 11.0-20261209 runs with Xvfb, GLX enabled, the
host's Linux libraries and disposable prefixes. Initialize the prefix
with `getcompatpath` and use `runinprefix` to capture console output.
Require the final completion marker. Without read-only CPU topology
under `/sys/devices/system/cpu`, the async fixture exited zero after
the first JSON decode without reporting completion.

With CPU topology mounted, both desktop async fixtures still stalled
intermittently with the SDK's Dispatch DLL. The [scheduling controls](#scheduling-controls)
isolate the lock cycle. `Foundation`, `AsyncControl` and `DispatchMain`
mount the source-built `dispatch.dll` and `BlocksRuntime.dll` beside the
executable. The fixture compares all export names and ordinals with both
SDK DLLs. The remaining runtime DLLs come from the staged installation.

The Swift callback fixture passes a captured closure into a C++ DLL as
`std::function`, checks a heap-backed MSVC string returned by value and
observes the capture's release after clearing the callback. The Swift
WinSDK fixture checks window creation, client resize, minimize, restore
and destruction on the private display.

Enable the separate C++ Vulkan probe with `BITMEADOW_WINDOWS_VULKAN=1` and
`BITMEADOW_TEST_DRM_RENDER_NODE` set to the designated NVIDIA render node.
The test restricts device mounts and selects the NVIDIA ICD. With GLX
disabled, Proton raised an exception in the Unix call for
`vkGetPhysicalDeviceSurfaceSupportKHR`. Enable GLX and select Mesa EGL
only for Xvfb. The probe requires Vulkan 1.3 and the Win32 extensions,
submits a solid clear to a FIFO swapchain and checks presentation status.
It verifies a timeline semaphore signal and 64 KiB of shared data after
export and import through opaque Win32 handles in one process.

Set `BITMEADOW_WINDOWS_ARTIFACTS` to a fresh absolute output directory to
retain each executable and its fixture DLL alongside the run's logged
SHA-256 values. Use the same bytes with the matching Swift and MSVC
runtimes for a native Windows comparison. The control returns 37.
All other programs must return zero and emit their completion marker.

Native Windows execution, a generated Swift header consumed by C++,
pixel comparison, swapchain recreation and runtime packaging remain open.

## Scheduling controls

The desktop Dispatch build applies the
[main queue fix](../../../windispatch/main.patch), which keeps the original
thread alive when a console program calls `dispatch_main()`. The probes
build it on demand, or request it by name.

```sh
collider build dispatch.windows-x86_64.desktop
```

After a change to Dispatch or the runner, repeat the three controls in
fresh private prefixes and require every nested Proton check to run.

```sh
BITMEADOW_WINDOWS_PROBE=1 collider --go-tool test -count=3 -failfast -v ./internal/fixture -run '^TestWindowsProbe$/^(DispatchMain|AsyncControl|Foundation)$'
```

[DispatchMain](DispatchMain.cpp) sends work to the global queue and
enters `dispatch_main()` without Swift. The worker enqueues a main queue
callback. Require all 32 successive callbacks to execute on the original
thread, including callbacks enqueued during a drain. This catches a
thread handoff even when the lock cycle does not occur. The Swift checks
require the detached result and the Foundation JSON round trip.

WineDbg's break-in thread also blocked on the loader lock. With
`BITMEADOW_WINDOWS_WATCH=stacks`, a [desktop parent](SchedulingStacks.cpp)
launches the child in the same disposable sandbox, waits eight seconds
and on timeout walks its threads with DbgHelp before failing. Use this
diagnostic separately from normal execution. Resolve Wine offsets against
the exact cached DLLs. Retain each failure when later runs pass.
