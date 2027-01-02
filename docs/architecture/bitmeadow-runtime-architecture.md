# Bitmeadow runtime architecture

This document is a current architecture reference, not an implementation diary.

## Invariants

- Bitmeadow supports exactly two desktop platforms: macOS 27 or newer on Apple
  silicon, and Linux on x86_64 processors of the x86-64-v3 level: systemd
  distributions with glibc 2.43 or newer, with Ubuntu 26.04 LTS as the link
  baseline. Public APT, DNF and pacman delivery remains [deferred](../distribution/linux-package-distribution-and-update-plan.md). Windows 11 on x86_64 is planned
  and deferred by the
  [Windows Vulkan app host plan](../platforms/windows/windows-vulkan-app-host-plan.md).
  That plan keeps native Windows qualification and evaluates Linux
  cross-compilation and Proton separately. Intel Macs and Linux and Windows
  on arm64 are not supported
  targets; the [Linux x86_64 build host plan](../collider/collider-architecture.md)
  retires the Linux arm64 build.
- Android arm64 is an application target for the Bitmeadow SDK. Bitmeadow
  applications run natively on Android through the [Android application host](../../platforms/android/gradle/README.md),
  which handles lifecycle events, input and Vulkan presentation.
  Each host passes the attached context's app-private files directory to
  its scenes through `UIHostServices.filesDirectory`. Views in the same
  Android app share the files while keeping independent UI state.
- Collider's Go declarations own every first-party Swift, C, and C++ module,
  and Collider builds each as a framework with `swiftc` and `clang`; no
  SwiftPM manifest describes Bitmeadow's own build.
- Collider, the build tool, is a separate Go module in `collider/`.
- Runtime processes exchange typed capabilities and narrow protocols, not ambient global state or unvalidated dictionaries.
- GPU resources stay GPU-resident through rendering, cross-process
  presentation, capture and scanout whenever the platform contract permits
  it. This includes Vulkan presentation on Android.
- One owner exists for each lifecycle, file descriptor, GPU object, process, session coordinate, and persisted artifact.

## Runtime graph

```text
nucomp session
       ├─ dbus-daemon (the session's private bus)
       ├─ accessibility bus
       ├─ BitmeadowCompositor
       │    ├─ Wayland server and desktop policy
       │    ├─ Bitmeadow render server
       │    └─ DRM/KMS presentation
       └─ BitmeadowShell
            ├─ BitmeadowUI product surfaces
            ├─ Wayland client/input/render runtime
            └─ Linux service projections
```

`nucomp session` starts the private session bus and the accessibility bus,
then starts the compositor. It waits for the compositor's typed readiness
report before starting the shell. At shutdown it revokes public control
access, stops applications, terminates the compositor and shell, then
stops the accessibility bus and the session bus.

### Session processes

A session is three long-running processes and one short-lived helper. A
process boundary buys privilege separation, fault isolation that a restart
can use, a different lifetime, or a part a third party replaces; a boundary
that only separates responsibilities is a module boundary instead.

| Executable | Lifetime | Owns |
|---|---|---|
| `nucomp` | `nucomp session` runs for the whole session; `nucomp msg` runs once | The session: its environment, private bus, children, readiness, the user's configuration, and the control socket. `nucomp msg` is the control client. |
| `BitmeadowCompositor` | The session, relaunched by `nucomp session` | DRM, Wayland, and the desktop model |
| `BitmeadowShell` | Relaunched by `nucomp session` | The bar, launcher, notifications, and lock screen |
| `BitmeadowShellPamHelper` | One authentication | PAM, whose modules are arbitrary system code |

- **The compositor is apart from everything else.** It holds DRM master and
  every client dies with it, so it never parses configuration, manages
  processes, or serves the control socket.
- **The shell is apart from the compositor.** A shell presents through
  Wayland. The supervisor owns [selection, private capabilities and
  recovery](../desktop/session/bitmeadow-session-contract.md#shell-selection-and-recovery).
  The compositor presents before the shell starts.
- **The session process is the root.** It outlives both children, so it
  relaunches either; it holds a connection to each, so it serves their
  configuration and the control socket itself, from the one reactor wait on
  the main run loop that also watches its children and its bus. There is no
  broker process. The supervisor attaches a new policy and Wayland
  endpoint pair to the compositor for each shell generation.
- **The PAM helper is apart from the shell.** A PAM module that hangs or
  crashes ends one authentication, never the shell holding the lock screen.
- **Quitting ends the session.** Ctrl+Alt+Backspace has the compositor exit
  with `SessionChildExit.sessionEnded`, and the supervisor ends the session
  as a success. A renderer or display thread that does not come back from its
  driver holds the exit up for a few seconds at most: the compositor exits
  without it, with `SessionChildExit.sessionCutShort`, and the supervisor
  clears the displays' color before the session ends. It relaunches a
  compositor that exits with any other status.
- **Relaunch is bounded.** A shell or compositor that exits again within ten
  seconds of its last relaunch, including during the relaunch itself, ends
  the session with its typed reason; so does the private bus exiting.
- **The session owns its processes by cgroup.** `nucomp session` supervises
  only from a cgroup the user's systemd manager delegates to it; started
  anywhere else, from a greeter, a VT login, or `collider run`, it launches
  itself as the delegated service `bitmeadow-session-<id>.service` and waits
  for it, and the compositor takes the login's seat through the
  `XDG_SESSION_ID` the service inherits. Each role runs in its own subtree,
  spawned straight into a leaf of it and supervised through its pidfd;
  ending a role kills its subtree, so a relaunch ends whatever the old
  process started, and the session's end leaves no process and no cgroup.
  Each start of the compositor or the shell gets a fresh leaf, so no child
  is ever started into a cgroup that was killed: kernels without the fix for
  spurious SIGKILL of `CLONE_INTO_CGROUP` children kill such a child at
  birth. A user manager and the cgroup v2 hierarchy are hard requirements.
- **Applications are units.** Each application the shell or `nucomp msg
  launch` starts runs as the transient service
  `app-bitmeadow-<name>@<random>.service` in `app-graphical.slice`, part of the
  session's unit: it outlives a shell relaunch, ends with the session, and
  carries the identity portals read. The windows the control socket reports
  name their client's unit.
- **Tests signal only what they own.** The session harness signals a role
  only through a pidfd whose process it verified runs in the session's
  cgroup, and owns a session through the cgroup its status file records.

## Platform and backend independence

Keep execution target, application host, graphics backend and presentation
integration independent. Swift compiled for WebAssembly describes a way
to execute code. A browser controls lifecycle, scheduling and services.
WebGPU supplies device operations in native and browser environments.
Only assembly selects a combination. Preserve one Swift application
model and `import Bitmeadow` across native and [Web targets](../platforms/web/bitmeadow-web-platform-plan.md).

A new host can reuse a backend. A new backend can serve an existing host.
Changing how a window presents a frame leaves application semantics, scene
planning and device selection algorithms intact.

Portable frameworks define the operations their consumers need. A backend
implements a capability such as drawing, shaping text or submitting GPU
work. A platform owns native resources, lifecycle and events. An integration
connects the two when an operation needs knowledge of both. Only product
or runtime assembly chooses the combination. Bindings describe foreign
APIs and their structural ownership rules.

| Consumer | Reusable backend | Integration responsibility |
| --- | --- | --- |
| Linux application and shell | Vulkan | Commit DMA-BUFs to Wayland surfaces and observe release |
| Linux compositor | Vulkan for composition | Present through DRM/KMS, including direct scanout without a draw |
| Android application | Vulkan and swapchain operations | Bind an `ANativeWindow`, qualify its surface and handle replacement |
| macOS application | Metal | Acquire and present `CAMetalLayer` drawables with the window's timing |
| Offscreen renderer | Vulkan or Metal | Supply a target without a window or display |
| Windows application | Vulkan | Bind a Win32 surface and manage the Vulkan swapchain |
| Browser application | WebGPU | Bind browser GPU objects to a canvas generation and submit within its presentation opportunity |
| Chromium portability checks | None | Run full Swift with explicit runtime imports and no application bindings |

Graphite paints on Metal, Vulkan and WebGPU. The
[Vulkan composer](../graphics/native-render-qualification.md#vulkan-composition-on-the-desktop)
composes the frames of the desktop and of applications on Linux, Android and
Windows, and the [Metal composer](../graphics/native-render-qualification.md#metal-composition-of-applications)
those of applications on a Mac. A page's are composed by its
[WebGPU composer](../graphics/native-render-qualification.md#webgpu-composition-in-the-browser).
The [browser qualification](../platforms/web/browser-graphite-qualification.md)
demonstrated shared WebGPU textures with full Swift. See the [Web rendering decision](../platforms/web/web-platform-qualification.md#rendering-decision).
Keep the code that knows
both Graphite and a device API with the backends. Keep code that also needs
a native window with its platform. Apply the same rule to a shaping
backend and its native font provider. Neither participant depends on the
integration that joins them.

Derive boundaries from existing consumers and failure cases. Prefer
concrete types and static specialization where they suffice. Add no
universal backend protocol, plugin registry or live switching mechanism.

Each host draws with one graphics API: Vulkan on Linux, Android and Windows,
Metal on Apple platforms and WebGPU in the browser. Product assembly
constructs that path concretely. A device that lacks a required capability
fails at launch with the capability's name, because no second API stands
behind it. A lost device is replaced on the same API: invalidate its
generation, reject its stale completions and keep the scene. Vulkan requires
1.3 with dynamic rendering, synchronization2 and timeline semaphores. The
renderer opens a device at 1.4 where the driver offers it, which Graphite
then uses. Nothing may need a 1.4 feature without a 1.3 path beside it.

Use the [Windows development checks](../platforms/windows/windows-vulkan-app-host-plan.md#linux-development-checks)
to verify that the target selects Win32 on either builder. Proton belongs
to test execution. Keep its environment out of application semantics,
platform selection and every graphics backend.

## Package graph

[Collider's declarations](../../collider/internal/modules/bitmeadow.go) own
the current graph. The Linux compositor reaches server and render
modules without the application umbrella or Wayland client dispatch.
The shell selects the window client independently. Use
[Collider's target graph](../collider/collider-architecture.md#frameworks)
to inspect direct imports, runtime helpers and the integration points
that still cross domain boundaries. Use this ownership map for changes to those boundaries.

| Sources | Responsibility |
| --- | --- |
| `frameworks/foundation/` | Geometry, physical keys, time arithmetic, handle ownership, synchronization and diagnostics |
| `frameworks/` | Graphics, animation, composition and layers, input events, windowing, presentation, the render model and its contracts, UI and the app model |
| `backends/skia/` | Renderer, text shaping and their Skia bridges |
| `backends/vulkan/`, `backends/metal/` | Device submission for each graphics API |
| `platforms/macos/`, `platforms/android/` | Native application lifecycle and presentation adapters |
| `platforms/linux/window-client/` | Linux application host and shared Wayland client stack |
| `platforms/linux/system/` | Linux primitives, reactor, D-Bus, process and DRM adapters |
| `platforms/linux/desktop/`, `platforms/linux/presentation/` | Accessibility and environment projection for applications, and dmabuf image import |
| `desktop/compositor/`, `desktop/shell/` | Wayland/DRM compositor and out-of-process desktop UI |
| `desktop/session/` | Session protocol, supervisor, command and host packaging |
| `desktop/ipc/`, `desktop/control/`, `desktop/config/` | Transport, control protocol, configuration and their services |
| `desktop/shared/` | Theme file work the compositor and shell both use |
| `frameworks/gpu/` | GPU contracts, math and profiling |
| `backends/metal/` | Metal 4 implementation of the GPU contracts |
| `bindings/wayland/`, `bindings/vulkan/`, `bindings/tracy/`, `bindings/cef/` | Protocol, graphics, tracing and CEF integrations |
| `platforms/web/` | Browser loader, bindings, host and qualification assets |
| `collider/`, `tools/` | Build graph, pinned toolchain definitions under `collider/toolchain/` and bootstrap, generation and installation commands |
| `integration-tests/` | Cross-product, platform, staged SDK and portability consumers and the rendering benchmarks |
| `sdk/` | Application, desktop, GPU and foundation facades and the tests that consume them |
| `sdk/package/` | SDK documentation, contributor skill, API and ABI baselines and distribution metadata |
| `third-party/` | Pinned external inputs, each with its own license |

A source directory identifies the owner of a change. Collider's
declarations decide what a module imports and where it ships, so moving
a file preserves its permissions, products, terms and the work of its
consumers. A module lives at `<owner>/Sources/<Module>` and a suite at
`Tests/<Module>`. Libraries that tests share use `Tests/Support/<Module>`
and programs a test starts use `Tests/Fixtures/<Module>`. Benchmarks and
sanitizer harnesses use `Benchmarks/<Module>` and
`SanitizerHarnesses/<Module>`. Use a subgroup for a subsystem with a
distinct responsibility, such as the shared Wayland client. Keep a
module's internal directories, public headers, module map, resources
and shader inputs with it. Bindings, Web assets, external consumers,
deployment files and tools keep the form their consumer requires.
Create a directory only for actual contents.
[Collider checks placement](../collider/collider-architecture.md#frameworks).
Move a module directly to its destination with every reference, without
forwarding modules, alternative lookup paths or symlinks, and follow the
[move checks](../collider/collider-build-qualification.md#module-moves).

Collider links no Bitmeadow module. It reaches product code through process
contracts such as the session launcher's options and supervisor status file.

[BitmeadowGeometry](../../frameworks/foundation/Sources/BitmeadowGeometry/Geometry.swift)
owns Point, Size, Rect and Transform. Bitmeadow and BitmeadowFoundation
re-export the module so clients can name these values in public signatures.
UI exposes the same values through public aliases. The layer implementation uses package aliases.
Host events, rendering and the Wayland seat can use the geometry directly
without importing UI. Coordinate spaces tied to surfaces, outputs and
buffers remain separate.

`BitmeadowFoundation` re-exports only geometry and diagnostics. Its complete
closure adds synchronization. The [domain declarations](../../collider/internal/modules/frameworks.go)
specify the dependencies of the former shared values and host operations.
Applications use `import Bitmeadow` for animation and graphics. Desktop clients
use `import BitmeadowDesktop` for windowing, application events,
composition, output topology and the render wake sink. The facade also
exports the window, popup and subsurface handles returned by the host.
The Wayland adapter keeps seats, outputs, layer surfaces, session locks,
screencopy and foreign toplevel tracking inside the package. Registration
errors follow the operations that produce them. The host supplies the
wake implementation and controls the event loop.

In the compositor, workers publish completions before setting a one-bit
render request. The first request wakes the Linux host reactor through
its control eventfd. The reactor locks across each nonblocking counter
operation and close. It never resumes a continuation under that lock.
A failed write wakes the suspended waiter independently so the owner
can report the terminal error. The actor claims render demand before
servicing it. A budgeted drain requests another turn for ready work
left behind. Shutdown closes admission before retiring the reactor.
No worker thread stands between an event and the main actor. The
[main run loop](../../platforms/linux/system/Sources/LinuxReactor/LinuxMainRunLoop.swift)
waits on libdispatch's main queue and on the completion eventfd of each
[reactor](../../platforms/linux/system/Sources/LinuxReactor/LinuxHostReactor.swift)
together, and resumes the reactor's wait from the main thread. Keep the
wait itself actor-isolated. A reactor wait therefore requires the main run
loop: a test suite, harness or benchmark that waits on a reactor enters
through it, as a shipping process does.
See [desktop handoffs](../desktop/desktop-handoff-qualification.md).

[PaintPayload](../../frameworks/graphics/Sources/BitmeadowGraphics/PaintPayload.swift)
stores one draw's variable-length data in a shared byte array. The
command's offset and length each fit UInt32. Its byte range must also
fit the target's Int indices. Size calculation includes the header and
four-byte verb padding. Encoding rejects unrepresentable slices and
inconsistent verb and point counts before mutating the recording.
Decoding checks the range and exact region sizes before reserving
storage. A malformed slice drops that draw and leaves other slices usable.

[TimeConversion](../../frameworks/foundation/Sources/TimeConversion/Nanoseconds.swift)
converts elapsed durations and finite second readings into bounded
nanoseconds. It has no clock source or epoch. [UIClock](../../frameworks/ui/Sources/BitmeadowUI/UIClock.swift)
owns interaction deadlines relative to its injected origin. Animation
sampling uses the presentation clock. The [Mac display link](../../platforms/apple/Sources/ApplePresentation/AppleDisplayLinkClock.swift)
supplies media time rounded to the nearest nanosecond. Elapsed telemetry
and animation durations discard sub-nanosecond fractions. Equal units
alone do not allow subtraction across clock domains.

Host events, UI controls and shortcuts share [BitmeadowInput.PhysicalKey](../../frameworks/foundation/Sources/BitmeadowInput/PhysicalKey.swift).
BitmeadowUI re-exports BitmeadowInput so an application importing only
Bitmeadow can use the key in its own public declarations.
The [Wayland client](../../platforms/linux/window-client/Sources/BitmeadowWindowClientWayland/EvdevKey.swift)
translates evdev positions. The [Mac host](../../platforms/macos/Sources/MacHost/MacVirtualKey.swift)
translates virtual keys. Both use `.unknown` for unmapped positions.
Text consumers insert the composed characters supplied by the input
method independently of the physical key.

The Bitmeadow umbrella selects the process host. An embedding owner can
instead supply its own [host](../../frameworks/application/Sources/BitmeadowApp/PlatformAppHost.swift)
and keep its existing loop. Each host owns one application lifetime.
Launch claims that lifetime before calling the initializer, materializes
each scene once and enters the host. Returning from the loop leaves the
application available for subsequent turns. Detach closes admission,
disconnects the scenes and then releases the application. A failed
launch unwinds adopted scenes through the same path.

[Linux assembly](../../platforms/linux/window-client/Sources/LinuxHost/LinuxApplicationAssembly.swift)
blocks process signals before entering the main loop. Standalone desktop
clients enter through `BitmeadowDesktopHost.runMainLoop` and await host
construction inside it. The shell already runs its own main loop.
Both hosts discover globals before creating the renderer. The seat owns
one selection across windows.
Closing a window shuts down its image requests. Closing the host also
retires the shared pasteboard and removes the global-change callback.
One AT-SPI service shares the reactor with Wayland. Its bridge exports
the attached scenes in order and drops a closing scene's action routes
before publishing removal.

Each Vulkan integration declares its mode before device selection.
Linux applications and the compositor share DMA-BUF allocation, import
and retirement. The Wayland presenter owns surface commits and release
points. DRM owns plane assignment. Android lifecycle code hands a window
generation to AndroidPresentation, which holds its own reference
through swapchain teardown. Use only advertised composition modes.
Prefer the monotonic presentation clock. A swapchain-local clock requires
both it and the monotonic clock to support device calibration. Otherwise
present when ready. The host draws in window coordinates. When the display
rotates those images, keep the successfully presented suboptimal swapchain
until resize or invalidation. Offscreen devices need neither integration.

The Vulkan device owns its queue. Each command pool owns its primary
command buffer. A swapchain owns its images and the presenter owns their
synchronization objects. Independent children have a single destruction
obligation. A borrowed image or semaphore carries the device generation
that issued it. Check the complete target before wrapping or submitting
it. Sharing dispatch addresses grants no right to record or submit
concurrently.

A submitted use outlives the call that encoded it. Direct drawing retains
each resource in its recording slot through queue timeline completion.
Graphite retains submitted backings through its completion serial. A
copy into a display without a GPU retains its images and semaphores
through its own fence.
Only the issuing copy slot can authenticate the ticket. The presenter
also holds the display reservation through scanout retirement. A client
release alone cannot retire GPU work. Drain work on the submitting owner
before teardown. Final child destruction never waits for the device.

### Apple application hosts

AppKit and UIKit own lifecycle, gesture interpretation, geometry and
system services. Shared UI owns command execution, selection, layout,
retained content and effects. Both hosts depend on `ApplePresentation`.
It imports neither host. Keep display demand, attachment generations,
Metal submission and retirement there. A shared publication can affect
multiple windows. Skip a window only when independence is proven.
One source supplies drawables to each window at a time. Keep discrete
edits and continuous work display paced outside AppKit geometry updates.

[Mac assembly](../../platforms/macos/Sources/MacHost/MacApplicationAssembly.swift)
creates [presentation services](../../platforms/apple/Sources/ApplePresentation/AppleApplicationServices.swift)
that select the device, render core, text backend and external images.
The controller supplies a window layer, logical size, backing scale,
published root and display target to the [window output](../../platforms/macos/Sources/MacHost/MacSceneController.swift).
The [Metal adapter](../../platforms/apple/Sources/ApplePresentation/MetalLayerPresenter.swift)
owns output geometry, acquisition, presentation and retirement.
The controller revokes the attachment before disconnecting the scene.
The render thread drains the queue before AppKit receives the termination reply. Each window owns its pasteboard. `BitmeadowUI.PasteboardAdapter` supplies
asynchronous transfer, cancellation and shutdown. The desktop product uses
the same adapter through its application facade.

The [UIKit host](../../platforms/ios/Sources/UIKitHost/UIKitHost.swift)
shares those services on devices. A window supplies a Metal-backed view
and derives scale, dimensions, safe area and refresh preference from its
own UIKit environment. Inactive foreground windows can still display
content. Backgrounding revokes that window's generation and disables
its link. When the last foreground window leaves, the render owner
settles painting and composition before returning control to UIKit.
Replacing a layer preserves the output and its outstanding submissions.
On return to visibility, a UI publisher must answer a new tick before
its output can display content, even if its bounds stayed the same.
UIKit divides one image cache budget among live windows and forwards
memory warnings to each UI context and the shared renderer.
AppKit alone can switch to transition acquisition. Simulator builds
exercise the same scene declarations with in-memory publication.

The [UIKit surface](../../platforms/ios/Sources/UIKitHost/SceneSurface.swift)
assigns one identity per contact. It sends confirmed samples through
the scene's existing input queue. Cancellation drops held motion as
well as capture. The [text responder](../../platforms/ios/Sources/UIKitHost/EditorInput.swift)
converts UIKit positions into UTF-16 offsets scoped to one focus session.
The retained editor owns selection, preedit and undo. Only a keyboard
that spans the bottom edge contributes a scene inset. Accessibility
elements follow semantic IDs and reject actions after detachment.

Each UIKit connection owns its [document picker](../../platforms/ios/Sources/UIKitHost/SceneDocuments.swift).
It coordinates a scoped read off the main actor and hands the application
owned bytes. Export uses a temporary protected copy. UIKit restoration
activities identify an app-owned document by UUID. The application owns
its durable contents. Cover the window before notifying the scene of
inactivity and remove the cover on activation.

There is one opinionated build: every integration compiles, with no profiles or feature flags.

A module boundary remains only when it owns behavior, visibility, a language or toolchain seam, focused tests, a supported product, or a process entry point. Thin executables depend directly on substantive testable runtimes; pass-through modules that only reshape arguments, translate an exit status, or re-export an unsupported product do not exist. `BitmeadowCompositor` therefore calls `RenderServerRuntime` directly, while the runtime and its focused tests stay separate from the executable's process-policy entry point.

A platform-specific module is reached only through imports conditioned on its platforms, and its sources also compile to nothing on every other platform: Swift files sit under `#if os(Linux)` (`#if os(Linux) || os(Android)` for the Vulkan renderer), and C sources and public headers under `#if defined(__linux__) && !defined(__ANDROID__)`, since Clang defines `__linux__` for Android as well. The SDK's generated package conditions dependency edges but not targets, and a SwiftPM build for another platform may still plan a conditioned target, so the guard keeps every build correct whatever its build system plans. The Wayland generator emits the guard on client dispatch, and Collider's Wayland generation adds it to `wayland-scanner`'s protocol sources.

Third-party source lives in submodules the monorepo root manages; first-party package directories are never submodules. A submodule that needs first-party patches points at a genuine upstream fork under `bitmeadowhq`, and Collider validates submodules but never mutates them.

Supported external Swift source products are `Bitmeadow`, `BitmeadowDesktop`, `BitmeadowGPU`, `BitmeadowGPUView`, `BitmeadowFoundation` and `BitmeadowSessionProtocol`. First-party cross-module APIs use `package` visibility. Dynamic libraries define deployment boundaries but do not automatically widen source API.

### Swift and C++ boundary

Prefer scoped typed buffers and lifetime-checked spans where the pinned
toolchain and imported API support them. Verify generated boundaries
on the target compiler. An acknowledged unsafe operation still needs an
ownership and bounds argument.

A Swift module that reaches C++ declares C++ interoperability (`Cxx`) and compiles with `-cxx-interoperability-mode=default`. First-party C and C++ shims are C modules with module maps that Collider compiles with `clang`, and C++ libraries (Skia Graphite) are reached through C++ interop. Keeping C++ types out of Swift domain models is held by review rather than by the module graph: the boundary carries opaque handles, scalars, and value structs of those.

- **Callbacks into Swift.** A Swift→C++ callback seam is a `std::function` typedef in the public header, which Swift satisfies with `.init { … }` over a thick closure. Swift implements a C++ virtual interface through an abstract base in the header and a bridge subclass holding those closures, file-local behind a `noexcept` factory returning `shared_ptr` or constructed directly.
- **No manual context.** A first-party seam carries no `void *` context, no paired release callback, and no `@convention(c)` trampoline: `std::function` owns its captures and destroys them. That destruction can run arbitrary Swift deinitializers, so a replaced or cleared callable drops outside any lock the seam holds.
- **C function pointers** are correct only where an external C library demands a function-pointer table (libwayland listeners, libdrm event handlers, PAM conversations). Seams Swift owns end to end stay Swift protocols (`AsyncRenderWakeSink`). Genuine Swift→C entry points (the JNI and headless-test harnesses) use `@c` / `@c @implementation`.
- **C headers parse as C++.** A first-party C header declaring a non-inline function wraps it in `extern "C"`, or callers emit mangled references the C implementation never defines, which fails at link time. `static inline` façades (`LinuxDBusC.h`) need no guards.
- **Exceptions stop at the boundary.** Swift cannot catch C++ exceptions, so an entry point into a throwing C++ library is `noexcept` with an internal catch-all.

### Memory safety at external boundaries

A client controls its messages, descriptors, storage and exit time. No
combination of them can make the desktop access invalid memory, trap on a
conversion or use a resource after its retirement. A rejection ends the work
that caused it and leaves unrelated work running.

- **Input.** Validate lengths, arithmetic, object state and descriptor counts
  before use, and dispose of unclaimed descriptors on every exit. Reject
  excess work before allocating for it, and restore capacity after a failure.
- **Shared memory.** Require a stable backing range for direct access, or
  read into owned storage with checked failure handling. A size check before
  mapping cannot guarantee later access. Treat pixels as mutable, and copy
  control data before validating it and using that same copy.
- **Callbacks.** Keep a context alive until its last callback returns,
  through cancellation and completion after its receiver is gone.
- **Graphics and display.** Track each use of imported storage through GPU,
  scanout and capture completion. A client's disconnect or a cancellation
  never authorizes early reuse.
- **Adapters.** Confine each unsafe operation to the smallest implementation
  that can uphold it, and document there how it establishes bounds,
  alignment, initialization, lifetime, thread affinity and reentrancy.

The [boundary inventory](../desktop/desktop-handoff-qualification.md#boundary-review)
records each boundary's owner, last use, tests and remaining assumptions.
Update it, its regression cases and its [sanitizer lanes](../collider/ci-architecture.md#sanitizer-lanes)
in the change that adds or alters a boundary. Review each new assumption even
when their number falls.

## Resource lifetime

Ownership enforces every resource's lifetime. An object that uses a parent
resource retains that parent, so no order of releases destroys a parent
before its children, and releasing the root of a graph releases it correctly
from any state it can reach, including a failed bring-up and a thrown error.

For independent handles, [OwnedHandle](../../frameworks/foundation/Sources/ResourceOwnership/OwnedHandle.swift)
holds the closing obligation. A consuming transfer hands the raw handle
and obligation to the recipient. Explicit disposal or destruction runs
the adapter's release operation once. The [Linux adapter](../../platforms/linux/system/Sources/LinuxPrimitives/LinuxRuntimePrimitives.swift)
validates descriptors before adoption, scopes each syscall borrow and
owns duplication and close. A failed duplication creates no owner.

- **Parents are lifetime objects.** A child retains its parent's lifetime type
  and releases itself in its own deinit:
  - every Vulkan device child and Graphite object retains
    `VulkanDeviceLifetime`, which retains `VulkanInstanceLifetime`. A
    process never lets its last instance go while it may open another
    device: destroying the last one unloads the drivers, and glibc never
    returns the static TLS a driver such as NVIDIA's takes each time it
    loads again, so the driver stops loading after about ten cycles.
    `GPUVulkan` opens every device on one instance that lives as long as
    the process, and the compositor brings up a replacement device's
    instance before it drops the lost one's;
  - GBM buffers, DRM framebuffers, GEM handles, and syncobj timelines retain
    `GbmDeviceLifetime` or `DrmDeviceLifetime`, which owns the descriptor and
    closes it through the seat for the primary node;
  - the Android `VulkanSurface` retains its `ANativeWindow` until destruction;
  - every client proxy retains its `WaylandClientConnectionLifetime`, and a
    request-created proxy retains its creator and object arguments, so its
    destructor request always precedes theirs;
  - a `SurfaceSnapshot` retains the registry that holds its name;
  - a [client upload](../../frameworks/rendering/Sources/BitmeadowRendering/ClientUpload.swift)
    retains its lease, the Swift server's charged snapshot, until the
    transfer that reads its staging completes. Wayland translates the
    wire format to premultiplied BGRA or opaque BGRX. Uploads and raw
    images share [checked storage bounds](../../frameworks/graphics/Sources/BitmeadowGraphics/PixelFormat.swift).
    Transfers require aligned rows and a full final stride. Raw images
    can omit the last row's padding.

  A Swift owner declares the members a C++ or Skia object depends on first,
  so they are destroyed last.
- **Dependencies point one way.** A component receives the siblings it
  depends on through its constructor and holds them strongly. A reference
  against that direction is `weak` and handles absence: the compositor
  server's policy, input control, session control, cursor plane, and output
  controls, and a host's callbacks into the runtime that owns it. `unowned`
  appears only where the referent strictly owns the referrer and nothing else
  retains it. The compositor's server owns its render service, and the
  service holds no reference back, so every buffer and snapshot release
  reaches a live renderer.
- **Lifecycle methods are protocol actions.** An explicit lifecycle method
  exists only for a transition visible outside the process with its own
  protocol: disabling CRTCs, revoking a DRM device when the session pauses or
  loses it, disconnecting a Wayland client, ending Xwayland, cancelling
  pending presentation callbacks, and ending a scene. None frees memory or a
  handle, and no step must be remembered in order. The compositor's teardown
  is exactly: stop accepting clients and revoke the shell's session,
  disconnect every client, end Xwayland, and cancel pending presentations,
  after the loop disabled the outputs. Releasing the runtime frees the rest,
  and the seat closes the DRM device after its last user. The shell's
  teardown is ending its scene.
- **A peer that goes away first ends only its own work.** The compositor
  ignores SIGPIPE: a write to an X server that exited, or to a clipboard
  transfer's pipe whose reader closed it, fails with an error its owner ends
  that one operation on.
- **Drivers stay loaded.** The Vulkan loader unloads its drivers with a
  process's last instance and loads them again for the next. A driver with
  initial-exec thread-local storage takes glibc's static TLS space on each
  load and never returns it; NVIDIA's stops loading after about ten. Each new
  instance therefore pins every library loaded so far for the process's
  lifetime, so a process sees the same devices however many instances it
  creates and destroys.
- **Release is tested from every stage.** Tests release a graph mid-operation:
  the renderer at each bring-up stage and with frames in flight, window-client
  surfaces and swapchains in every order, the Wayland runtime mid-drag,
  mid-selection, mid-lock, and with Xwayland running, and the compositor
  runtime after a failed bring-up and mid-frame. They run under the address
  and undefined-behavior sanitizers and the Vulkan validation layer.

## Compositor ownership

The compositor keeps its model, protocol dispatch and display coordination
on the main actor, and its renderer on [a thread of its own](#rendering-and-presentation).
A protocol resource can disappear before a window or
its last presented image. A window ID identifies one managed lifetime.
Transactions match the window and its configure serial or X11 content size.
Destroying a window cancels its waiting transaction.

An output-filling background layer surface shares the screen's square
edges and casts no shadow. The same geometry on a panel keeps the panel's
own edges. The role grants no opacity. The shell presenter declares the
logical wallpaper region only with an opaque rendered frame, and clears
the declaration otherwise. Composition also checks clipping and opacity.

- `CompositorInput` owns libseat, libinput, device settings and XKB.
  Its input source acquires each libinput event as an owned record with a
  sequence, a monotonic timestamp and a device number it never reuses,
  into a bounded queue. The main actor serves a bounded number of records
  each reactor turn, before client requests, and interprets each against
  the pointer and the layout as they are then. Pointer motion is in points,
  equally far on every output whatever its scale. The seat's input boundary records what each physical and virtual device
  holds, so only a key's or button's first press and last release reach
  clients. Seat transitions invalidate input serials, cancel gestures and
  reset focus before subsequent device events.
  The main actor releases a removed input device's libseat ID before
  transferring its final descriptor to a serial close queue. The kernel
  can sleep during that close. No native input or seat handle crosses
  threads. Drain the queue before acknowledging disable or closing the
  seat. Keep at most 32 closes in flight. Close overflow, failed releases
  and DRM descriptors synchronously.
- `CompositorXwayland` owns the X server process, XCB, X11
  properties, selection transfers and the X window manager. The Wayland
  adapter consumes the server socket and ties its managed client to that
  process. A committed role supplies a [ticket](../../desktop/compositor/Sources/CompositorXwayland/SurfacePairings.swift).
  Losing either side retires the match, including an unpaired ticket.
- `CompositorWindowManager` checks request origin, role and mapping.
  An application can request maximization before mapping. Desktop actions
  require a live managed window and an unlocked session. Seat focus drives
  X11 keyboard focus. Protocol replies and configure ordering stay with the
  peer adapter.
- The [surface scheduler](../../desktop/compositor/Sources/CompositorWaylandRuntime/SurfaceScheduling.swift)
  exposes timing, placement, readiness and transaction queries. Desktop
  protocol objects read [projections](../../desktop/compositor/Sources/CompositorWaylandRuntime/DesktopProjections.swift)
  and submit requests by identity. Cursor images and upload descriptors
  live in `BitmeadowRendering`.
- The server keeps what the render device can do: its main device, the
  DMA-BUF layouts it samples and the client color spaces it converts. They
  are fixed at bring-up, so the desktop advertises them and checks clients
  against them without asking the renderer. What an output's
  [planes](../../desktop/compositor/Sources/CompositorServer/DisplayPlanes.swift)
  can show belongs to the output backend.
- The desktop owns [client synchronization](../../desktop/compositor/Sources/CompositorServer/ClientSynchronization.swift)
  on its own opening of the render node. It imports clients' syncobj
  timelines, waits for their acquire points and signals their release
  points. The renderer gets a fence with each import and reports the end of
  each use, so it never sees a timeline.
- The desktop names each surface's content and sends its
  [buffers](../../desktop/compositor/Sources/CompositorServer/RenderDmabuf.swift)
  to the renderer without waiting. An import shares ownership of the plane
  descriptors, so the client may destroy the buffer meanwhile. The renderer
  reports a buffer it could not import after the call that sent it. The
  surface then shows nothing, unless a newer commit has replaced that
  content.
- The desktop names every [request](../../desktop/compositor/Sources/CompositorServer/CompositorRenderService.swift)
  to the renderer and never waits for its outcome. The renderer takes
  requests in the order made and answers each once. The [answers](../../desktop/compositor/Sources/CompositorRendererLinux/RenderAnswers.swift)
  wait in one queue, in the order the renderer knew them, and the first one
  wakes the desktop. Its [side of the service](../../desktop/compositor/Sources/CompositorRenderRuntime/DesktopRenderService.swift)
  gives them in a turn of its own, before it dispatches clients. The turns
  continue while the session is paused, because clients still wait for
  answers then. A cancelled request gets none. One for memory cannot be
  cancelled: the Wayland display holds [credit](../desktop/wayland/swift-wayland-architecture.md#memory-for-a-snapshot)
  for it and reuses or frees what arrives. This covers the memory client
  images are copied into, frame and window copies, cursor reads, snapshots,
  returned client buffers and the trial import behind a
  `zwp_linux_dmabuf_v1` buffer. `create` answers the client when the renderer
  does. `create_immed` gives the client its buffer at once and reports only a
  refusal. Which copies a frame took is part of that frame, so its reply
  names them.
- A [snapshot](../../frameworks/rendering/Sources/RenderModel/RenderSnapshot.swift)
  has a name before it has a picture. A closing or resizing window's layers
  show the name from the moment the transition starts, and draw nothing for
  it until the renderer fills it in. A picture that arrives after the last
  holder let go retires at once. When the renderer cannot take one, a
  resizing window shows its live content again, and a closing window fades
  out without content.

### Owners and handoffs

A ready operation waits only for work it depends on and a bounded share of
its owner's time. Each mutable state machine has one owner, and no owner
waits synchronously for another. Give work a thread of its own only when it
blocks, needs one thread or misses a measured latency without one. The
[routes and budgets](../desktop/desktop-handoff-qualification.md) record
today's owners, their waits and their limits.

- **Isolation.** Swift isolation expresses ownership. An owner that needs one
  OS thread has a serial executor served by that thread. No blocking call,
  driver wait or thread join runs on the cooperative pool or the main actor.
  A native object dropped on another thread is released on its owner.
- **Suspension.** A transition is synchronous within its owner. Commit the
  reservation and its generation before suspending, and check on resuming
  that they still name the same operation. Finish changing a queue or table
  before calling handlers.
- **Channels.** Each names its producers, consumer, ordering unit, item and
  byte limits, rights, wake, refusal and close. Reserve room for the result
  before starting the work, and count queued, running, cancelled and finished
  work against one limit until its last use.
- **Wakes.** Publish before waking and look again after draining. A wake
  carries no authority to release storage. Drain a bounded amount and take
  another turn while work remains. A wake that fails for good ends its route
  with an outcome.
- **Fairness.** Serve sources in rounds: one interrupted resumes at the tail
  it did not serve, and new arrivals wait for the next round.

| Traffic | Admission and delivery |
| --- | --- |
| Published scene | Keep the newest unclaimed snapshot, and take over its predecessor's damage and obligations. |
| Cursor position | Keep the newest authorized position of each output. |
| Input and protocol operations | Preserve order and transitions. Bound service, and stop admission at the source. |
| Presentation, buffer uses and releases | Reserve completion records at admission. Retire each exactly once, cancelled or not. |
| Lock, revocation, device loss and shutdown | Keep control state apart from data queues, with a generation and an answer, so a full queue never delays it. |
| Diagnostics | Bound storage and count drops. Never hold up a frame or input. |

Shutdown and revocation stop admission first and refuse stale work at every
step that cannot be undone. Work the kernel or the GPU accepted runs to its
end, and its resources stay reserved until then: a timeout never authorizes
reuse. A receiver outlives its last producer, and a descriptor leaves the
reactor before it closes. An owner that does not answer ends with the
process, never the other way round.

## Rendering and presentation

[Typography](../../frameworks/typography/Sources/BitmeadowTypography/TextSystem.swift)
owns font resolution, layout requests and the lifetime of shaped layouts.
The host installs its font service. The Skia text backend implements shaping
and reports cache metrics. The
[editor model](../../frameworks/typography/Sources/BitmeadowTextEditing/TextEditorModel.swift)
owns selection, marked text, undo and credential extraction. It needs only
text metrics and the secure erase primitive. BitmeadowUI re-exports it and
connects it to views, focus, clipboard services and input methods.
[Text metrics](../../frameworks/typography/Sources/BitmeadowTextMetrics/TextMetrics.swift)
carry line geometry and source positions without a live backend.

The UI owner keys built-in drawings by their named property, input values
and incoming graphics state. Reuse restores the outgoing state and rebases
payload, text and effect references into the ordered view recording. These
slots stay on the main actor. Custom overrides always record the entire view.
Layer transactions continue to publish complete comparable values. The
paragraph registry owns the shaped text. A renderer can retain
[rasterized glyphs](../graphics/rendering-architecture.md#glyph-composition)
without retaining a paragraph or font.

[PaintReplayIndex](../../frameworks/rendering/Sources/RenderModel/PaintReplayIndex.swift)
indexes consecutive ranges in recording coordinates for bounded lists of
at least 64 commands. Filled path bounds include every control point.
Apply each draw's affine transform and keep state commands in source order.
Pointwise destination blends retain every contributing predecessor.
Strokes, uncertain glyph ink, filters, shaders and invalid bounds disable
culling. Only a preserved backing permits a query. Expand the pixel clip
by one pixel for antialiasing before mapping to local units. The original
payload and complete list remain authoritative for fresh targets.

A view names the rectangle it draws anew, not the pixels that change.
Planning adds what drawing reaches past it, because only planning knows the
output's scale. A painting redraws the pixel beyond each edge, which
antialiasing colors even where the edge lies between two. An output that
shows the painting resized or between pixels repairs one more, which
filtering blends in. A client's damage has its own filter margin already.
New content alone repairs the pixels that show it and leaves the layer's
shadow as it is.

Each native frame driver and browser window renderer owns one disposable
[compiled scene](../../frameworks/rendering/Sources/RenderModel/Planning/CompiledScene.swift).
Its index maps layer identities to local geometry, scroll offsets, effect
groups and the local portions of damage signatures. It retains scaled
clips separately and shares ordered child ranges with the latest revision.
Attach inherited opacity, placement and clipping per appearance. Recompute
geometry when resizing or output alignment changes its bounds. A translated
parent leaves its children's local records intact.

Sampling preserves the publication's source, revision and model delta.
The sampled tree records the layers written by animation and property
links separately. Recompile the union of those writes in both samples
so returning to the model removes old overrides. Time alone cannot
identify a scroll reading. Across publications add the model delta
when its base matches. Otherwise compare shared pages in both directions
or rebuild for a new source. Model layers, content bindings, compiled
records and sparse clips have independent indices using the
[same page structure](../../frameworks/rendering/Sources/RenderModel/LayerTable.swift).
A held view keeps its pages and publication lease until its last reader
finishes.

An existing painting can be replaced by a compact entry in the
[layer transaction](../../frameworks/composition/Sources/Layers/LayerTransaction.swift).
Validate every target and any ancestor removals before writing. A layer
cannot also receive a creation or a general content write in that batch.
The binding names one immutable resource. The publishing table stages
damage separately and joins both with the stable node for a full read.
Transfer the damage dictionary to the snapshot after removing writes
that affect only properties. Keep those layer IDs in the change set.
Any stable write before publication cancels the proof of a binding-only
edit. On an adjacent revision the compiler can update just the old and
new paint consumers, provided neither animation sample wrote that layer.

Index immutable paint lists by image, text and runtime effect. Track
material roles and scale-dependent raster producers separately. Image
replacement under the same handle evicts affected native paint textures.
Device residency and per-output presentation history stay with their
existing owners.

[PaintedImages](../../frameworks/rendering/Sources/FrameExecution/PaintedImages.swift)
decides which paintings are drawn into images of their own, what of an older
image still holds and when each goes. It names no device.
The [Graphite producer](../../backends/skia/Sources/Renderer/render/PaintProducer.swift)
draws what it asks for. A painting of more than 2048×2048 pixels is kept in
tiles of 1024, so showing or changing some of it costs that part. One that
shows whole and is drawn anew everywhere takes as few tiles of up to 2048 as
cover it, because each tile replays the commands that reach it.

A shadow has no image. The planner resolves its shape, radii, blur and
color at output density (`ShadowQuad`), with the layer's scale applied to
the whole decoration, consistent with its damage footprint. The composers
work its [coverage](../graphics/rendering-architecture.md#shadows)
out in a shader for the pixels a frame repairs. A large shadow is one color
but for a band along its edges, and its middle is drawn as a plain fill
(`ShadowQuad.flatMiddle`). One with no blur is planned as a borderless
rounded rectangle. See the [shadow checks](../graphics/native-render-qualification.md#shadows).

Publish a paint cache entry as an image view after its last
write. The view keeps the Graphite surface alive. A partial repaint
samples the preceding revision into a fresh surface. No writer returns
to a backing before its previous readers finish.

For [eligible text](../graphics/rendering-architecture.md#glyph-composition),
the native composer places glyphs from an append-only atlas. The two
devices share placement, grouping, clipping and retirement rules.
The native composer packs other small, simple paintings onto shared
[pages](../../frameworks/rendering/Sources/FrameExecution/PaintPages.swift).
Each row groups nearby heights to accommodate fractional scaling. The
row spacing leaves less than an eighth of a painting's height in padding.
The Vulkan painter keeps a page's Graphite canvas across recordings.
Each recording that writes the page hands it off once. Returning the
allocation to the pool drops the canvas and preserves the device's
image layout.
Each place owns its clip and sampling bounds. A whole repaint of the
same size and color range can keep the place of a superseded revision.
The graphics queue orders the write after earlier submissions' reads.
A reader in the current recording still needs the old pixels, so the
new revision takes another place.

A page has one writer for its whole life, Graphite's recording or the
processor. A render pass loads and stores a whole texture, so it would undo
what the processor wrote beside it. The
[Metal painter](../../backends/metal/Sources/PaintingMetal/GraphitePainter.swift)
gives the processor every small standard-range painting that is one text
layout. Skia draws it with the same glyph masks into a linear texture's shared
memory, and Graphite then has nothing to submit. Other painters record
everything. The processor waits for no queue. It writes over a place only
once the device has finished every submission that read it, and otherwise
takes another. When the last painting leaves a page,
the encoder can still bind it by number until that recording ends.
Discarding a recording invalidates its new entries. A painting leaving
a page is redrawn whole.
The [paired captures](../graphics/native-render-qualification.md#paired-painting-and-repair)
check the resulting copies and pixels.

The [frame planner](../../frameworks/rendering/Sources/RenderModel/Planning/PresentationWalk.swift)
walks the retained revision for one target. It keeps ordered appearances
separate from unique resource uses. A [paint production](../../frameworks/rendering/Sources/RenderModel/Planning/PaintProduction.swift)
binds local commands and their image dependencies to a revision, damage
and scaled extent. A tinted image samples coverage. Destination blends
read the earlier paint in that local image. Backdrop operations sample
earlier contributions in the output. Rendering assigns cache entries,
records passes and submits them in dependency order. Graphics describes
[output color](../../frameworks/graphics/Sources/BitmeadowGraphics/OutputColor.swift)
and [source encoding](../../frameworks/graphics/Sources/BitmeadowGraphics/SurfaceColorSpace.swift).
The backend determines whether it can perform the conversion.

The [rendering architecture](../graphics/rendering-architecture.md)
defines the intended split between portable frame ownership, painting
and native composition. [FrameExecution](../../frameworks/rendering/Sources/FrameExecution/PreparedFrame.swift)
owns what a frame's execution decides without a device: the prepared
frame and its staleness, image residency, frame records, output color and
the contract with a presenter. It names no Skia, kernel or window system
type. [Admission](../../frameworks/rendering/Sources/FrameExecution/FrameAdmission.swift)
decides which frame each output takes next, and settles what the frame
was to show once its display answers. The [composition store](../../frameworks/rendering/Sources/FrameExecution/CompositionStore.swift)
and the [retained group](../../frameworks/rendering/Sources/FrameExecution/RetainedGroup.swift)
decide when an image is made, what of it a frame can build on and when it
goes. [Frame stores](../../frameworks/rendering/Sources/FrameExecution/FrameStores.swift)
hold them with the painted images and the storage they share, and settle
them in one order as a frame begins, is drawn, submitted or discarded,
and as its display answers. A backend makes those images and draws the
passes it is given. The [submission ledger](../../frameworks/rendering/Sources/FrameExecution/SubmissionLedger.swift)
numbers work in the order the queue takes it, across every context a
renderer has. With 64 submissions unfinished it takes no more frames,
copies or readbacks. Displays pace their frames well below that, so it
holds back only a device that has fallen behind and callers that nothing
else paces. The [render core](../../backends/skia/Sources/Renderer/render/RenderCore.swift)
drives them with one device for Graphite drawing and image exchange. It
keeps the compiled scene, the admission and the submissions when that
device is lost, and gives up every image.
The [presenter](../../frameworks/rendering/Sources/FrameExecution/PresentationBackend.swift)
agrees with drawing on the borrowed target type. DRM also supplies a
direct scanout decision paired with the device's ability to pin the
accepted image for copies. Both paths share the same output ledger.

Each output's frame is [prepared](../../frameworks/rendering/Sources/FrameExecution/PreparedFrame.swift)
as an immutable value before its target is acquired: the plan, the paint
content it names, its colors, damage and cursor, and the copies it may
serve. It holds no GPU object. Recording draws exactly that value and
never reads the scene. It refuses a frame whose device, output, lock,
resources or composition history has moved on, and leaves the copies the
frame named waiting. Asking for a frame takes the output's damage, so a
newer scene is damage for the next frame and never cancels one in
preparation. What clients commit meanwhile waits in the
[renderer](../../desktop/compositor/Sources/CompositorRendererLinux/CompositorRenderer.swift):
a frame shows its clients as they were when it was asked for, which is what
the desktop answers them for.

Drawing a frame does not show it. The core [offers](../../backends/skia/Sources/Renderer/render/RenderCoreFrameOffers.swift)
each composed frame or client buffer to its output's display, which
accepts it, refuses it or decides later. Only that answer settles the
frame's damage, copies, count and revision, once. Until it comes the
output shows what it did and takes no other frame, while other outputs
draw and the scene moves on. Detaching the output refuses the frame, and
an answer that arrives afterwards changes nothing.

On DRM, drawing and display are separate objects that never call each
other. The [scanout renderer](../../desktop/compositor/Sources/CompositorRendererLinux/ScanoutRenderer.swift)
owns the buffers frames are drawn into, the fences that complete them and
the client buffers a plane may show instead. The
[display device](../../desktop/compositor/Sources/CompositorRendererLinux/DRMDisplayDevice.swift)
owns each output's planes, cursor, atomic commits and flips, and knows no
GPU. It keeps every buffer it scans out reserved. They exchange
[requests, offers, answers and flips](../../desktop/compositor/Sources/CompositorRendererLinux/ScanoutExchange.swift).

Each lives on [a thread of its own](../../desktop/compositor/Sources/CompositorRendererLinux/OwnerThread.swift)
from bring-up to its release. Its [owner](../../desktop/compositor/Sources/CompositorRendererLinux/ThreadOwner.swift)
takes work in one order, and nobody waits for it on the spot: others either
post a request or suspend until its answer and run other work meanwhile.
Nothing either thread runs holds a desktop object, so only answers come
back. A request carries the answer it owes. If the request is dropped with
its thread, the desktop hears the one it was made with.

- The renderer's thread draws, imports, uploads, copies and collects what
  the GPU finished, so a slow frame delays no input, client or flip. It
  sleeps until new work, a completion fence or the next poll.
- The threads of the [preparation pool](../../desktop/compositor/Sources/CompositorRendererLinux/PreparationPool.swift)
  decide what each frame draws and repairs, from values alone. All displays
  share them, whichever GPU draws them, so one display's frame is prepared
  while another's is prepared or drawn. The frame that has to start soonest
  goes first, one thread is kept for a frame with little time left, and no
  frame waits for one that came after it was due.
- The display's thread commits, takes page flips and applies modesets. It
  sleeps until new work, an event of the DRM device or the fence of a
  capture its controller writes. Only a modeset blocks it.

The display thread assigns each atomic attempt requesting a flip event
a nonzero 64-bit cookie. Frames and cursor updates share one sequence
across output replacements on the device. A rejected attempt consumes
its cookie. On acceptance the cookie becomes the serial in a
[display submission](../../desktop/compositor/Sources/CompositorDisplayPlanning/DisplaySubmissionID.swift)
alongside the output and its binding generation. Virtual displays supply
their own serials. Neither renderer attempts nor GPU submissions identify
a display commit.
Only the pending cookie and a matching CRTC when supplied can rotate
the buffers. A timestamp plays no part in this match. The event drain
borrows the device synchronously. No Swift object travels through KMS.

The display thread reads complete DRM records in bounded batches and
dispatches flips, sequence replies and image observations in wire order.
On a CRTC advertising image ABI 1, a frame can request a separate
observation. Each binding retains at most six outstanding identities
and their expiry times. It drops expired requests on demand. At teardown
it logs aggregate outcomes and outstanding requests without waiting. A late
result can still match after the next flip. Only ordinary completion
rotates the buffers and opens the scheduling slot. A separate queue
retains the completed frame's identity, timing and cursor position.
It holds no storage references. The desktop keeps the corresponding
composition timing, plane and lock submissions keyed until feedback.

For fixed refresh on the driver's qualified primary timing, use the
same image evidence for composition and uncovered direct scanout. The
display waits for the client's acquire fence before committing a direct
buffer. Report projected first active scan only after completion and
the end of the estimated clock error interval. Reject a projection
before readiness, behind the previous presentation or beyond the
50 ms deadline from flip receipt. Preserve presentation order across
cursor commits. At eight queued reports, expiry or retirement, settle
unresolved heads with approximate receipt time. An unsupported result
also uses receipt time. Neither result supplies a physical count or
claims a hardware clock. Wayland feedback, lock coverage, shown windows
and copy timestamps settle together. Late evidence cannot settle them
again. The [image observation contract](../desktop/compositor/compositor-hardware-qualification.md#image-observation-contract)
keeps scheduling independent of this estimate.

The [presenter](../../desktop/compositor/Sources/CompositorRendererLinux/DRMScanoutPresenter.swift)
is the desktop's side of both. It asks an output's display for one commit
at a time and hears what became of each, so it answers the desktop's
questions from what it heard: whether an output takes a frame, whether a
plane shows a cursor and which client layouts scan out. A
[frame](../../desktop/compositor/Sources/CompositorRendererLinux/FramePass.swift)
goes from the renderer to the pool, back to the renderer and to the display,
and its answer back to the renderer
without the desktop, so a frame once asked for reaches the screen even
while the desktop stands still. When the display refuses a client buffer,
the renderer draws the same frame composed.

A virtual output composes offscreen without a display to keep up with, so
its renderer stays on the main actor behind the same
[queue of requests](../../desktop/compositor/Sources/CompositorRendererLinux/RenderAnswers.swift).

An output that could not take a frame says when it can. That can happen
while the reply that it could not is on its way. The [output backend](../../desktop/compositor/Sources/CompositorRenderRuntime/OutputReadiness.swift)
keeps it until then and reports it once, after the reply.

The display commits a frame once its fence signaled and the CRTC is free,
and waits for both itself, so a GPU still drawing holds back no commit of
the cursor plane. The display holds the buffers of an accepted frame and
reports the flip with the
frame's submission, its acceptance and the moment its fences signaled. The
renderer and the desktop may hear of either late, so each message names the
binding it was made for. The display refuses a frame drawn for a replaced
binding. A flip on one frees what its frame used and completes nothing on
the new one.

An output's [attachment or replacement](../../desktop/compositor/Sources/CompositorRendererLinux/RendererTopology.swift)
crosses them as requests too. The desktop reads the connectors and names
each new binding. The display finds its planes, size and color. The
renderer makes the buffers, and before a modeset draws the first one black.
The session can pause or an output take a flip before an answer comes, so
the desktop checks again after each one that the change may go ahead. Until
the modeset applies, the outputs keep their bindings and buffers.

A pause stops new frames at once. The display disables its outputs together
once their last frames flipped, and the seat is given up when it says so. A
[shutdown](../../desktop/compositor/Sources/CompositorRenderRuntime/SessionShutdown.swift)
asks for the same and waits a bounded time. If a flip never comes, closing
the device disables the outputs instead. Then the renderer ends after
everything asked of it, the display after the last frames drawn, and the
main actor releases the device.

The display device's [handles](../../desktop/compositor/Sources/CompositorRendererLinux/drm/DrmClientScanout.swift)
for buffers from another device are counted in one table. The renderer
imports into it and the display releases from it, each on any thread.

Everything drawing and display exchange is an immutable value or an object
that either side can release last: buffers, framebuffers and
[fences](../../desktop/compositor/Sources/CompositorRendererLinux/ScanoutSwapchain.swift).
Each fence closes its descriptor with its last holder. The renderer alone
keeps what its next frame needs of a buffer, such as whether one was
submitted to it. GBM allocation and release on one device take turns behind
a lock. The presenter works out which client layouts an output scans out
from the facts of both devices, without asking the renderer.

Whoever creates a render core owns it, with its device and everything
they hold. The renderer names no actor, so the compiler keeps a core
inside its owner's isolation, and any thread can own one. The Linux
compositor's render owner creates one for its displays. Every other host
creates its core on the main actor today. Releasing a core waits for the
GPU and frees native objects, so a main-actor class that stores one, or
its device or swapchain presenter, ends in an `isolated deinit`. A plain
deinit runs wherever the last reference goes, and the compiler does not
report it.

Three things cross owners. Publications are immutable. A
[client upload](../../frameworks/rendering/Sources/BitmeadowRendering/ClientUpload.swift)
carries staging, a receipt and a lease that each side may be the last to
release. A [snapshot name](../../frameworks/rendering/Sources/RenderModel/RenderSnapshot.swift)
can lose its last holder on any thread. Its texture then waits for the
core's owner, which releases it when it plans a frame, takes a snapshot
or polls the GPU.

The [DMA-BUF layout](../../frameworks/rendering/Sources/DmaBufLayout/DmaBufImageDescriptor.swift)
separates dimensions, format, modifier, planes and intended use from
the Vulkan image, acquire wait and attachment release. The caller owns
borrowed descriptors. The Vulkan import consumes one duplicate per
distinct descriptor, including on failure. When linear video planes
share memory, verify the device's mapped extents before binding. Both
planes must fit the image allocation at the declared offsets and pitches
without overlap, including any padding. Refuse an incompatible import
even when KMS could show it. The compositor must still be able to sample
it after a transition. A Wayland buffer owns one
identity for its immutable planes and layout and names the connection
that made it. Each device owner keeps what it made for a live identity:
the Vulkan device one sampling import, starting with the import that
proved the buffer at creation, and one capture import, and the DRM
display one KMS framebuffer. Neither a descriptor number nor a surface
or protocol ID identifies storage, and two buffer objects over one
allocation each import it. Attachments of one buffer share its sampling
import and the one view the composer samples it through. Graphite never
sees a client's image. Each submission that samples one acquires it from
the foreign queue family and returns it in `GENERAL`, so the client owns
its pixels between submissions. Only imports past their last submission and copy,
with no source left to admit another copy and no attachment holding
them, return to the idle set. A connection keeps at most sixteen idle
imports of each kind and the device sixty-four; past either limit the
least recently used one closes. The limits count imports, not bytes,
because the protocol owner holds each live buffer's planes whether or
not the device imported them. Once the client destroys a buffer and its
last reader releases it, the protocol owner tells the renderer, which
closes its idle imports and framebuffer. A framebuffer the kernel
refuses for the buffer's own layout (`EINVAL`, `ERANGE` or
`EOPNOTSUPP`) stays refused for that identity; any other refusal is
asked again at the next attachment. Every attachment gets a fresh
content revision, acquire state and release ownership. Device teardown
drops the idle sets. Linux keeps its independent scanout reference
until plane replacement.

A device is chosen by what it can do, never by its vendor or driver
version, which are logged as evidence and never steer a code path. A
capability becomes required only once every supported device has it.
Anything narrower is discovered when the program runs, and its absence is
one named failure or a stated fallback. [One table](../../frameworks/rendering/Sources/DmaBufLayout/DrmFourcc.swift)
lists the client formats, for what linux-dmabuf advertises and what buffer
creation accepts. Every buffer names its layout: the compositor allocates
from the layouts that all of a buffer's readers and writers take, and it
refuses a client buffer whose layout is implicit.

Only a device with a client upload queue accepts CPU staging. Metal
composes imported textures without either optional operation.

The retained render model and renderer are platform-neutral. Platform
presenters supply window, buffer or DRM targets and explicit synchronization.
The Linux compositor attempts [direct scanout](../desktop/compositor/direct-scanout.md)
when the eligibility checks pass and falls back to composition on
rejection. A new composition records output copies in the frame's
submission. A direct or unchanged frame uses a separate submission
for copies. Delivery follows copy completion and the
corresponding presentation. Capture alone never forces composition.

### Frame requests

The [desktop](../../desktop/compositor/Sources/RenderServerRuntime/Desktop.swift)
asks its [backend](../../desktop/compositor/Sources/CompositorRenderRuntime/OutputBackend.swift)
for each frame with one immutable request. It names the output's binding
and target and leases the scene revision with the lock composition that
limits it. It also carries the output's cursor, the fullscreen client
the display may scan out, and the output's color adjustment: night light
and a client's gamma ramp. The desktop holds the adjustment, so it outlasts
a mode change or a new binding. Client images reach the renderer in one
order with the requests: a frame shows every image sent before its request
and none sent after. The backend gives every request exactly one reply:
submitted, unchanged, blocked, rejected or failed. A submitted frame then
reports its flip or its discard.

Nothing asks an output to present what it already shows. A request that
finds nothing new is unchanged, and that reply paces the clients that
committed for it. A window nothing shows can therefore commit freely
without flipping a display.

The reports on one output arrive in order. Nothing orders two outputs,
or a report against what the desktop does meanwhile. The desktop
therefore [latches](../../desktop/compositor/Sources/CompositorWaylandRuntime/LatchedFrame.swift)
the commits, callbacks and lock a frame shows when it asks, and settles
the reply against that latch, never against current state:

- A reply matches the clock's request, a credit matches its wait and
  completion matches its accepted submission. Replacing the binding
  abandons the clock's work and requests it again. A late reply still
  drains what its frame held.
- A frame requested before the lock cannot cover it, however late its
  acceptance or flip. A scanned-out client buffer never covers it.
- A commit stays unsettled while a frame that latched it awaits a reply,
  even once newer commits replace it. Its feedback resolves once.
- The renderer names the content each view read. A view of other content
  than the latched commit's does not present that commit.
- Callbacks committed during composition wait for the next frame.

A rejected promotion followed by composition contributes one submission.
Only a proven unchanged image settles motion against an earlier flip.

A reply names the copies of the output its frame took, with that frame's
number and damage. They wait for the frame's own flip, or carry the last
one when the frame was unchanged. A subsequent frame cannot supply their
timestamp. Their pixels can arrive before the reply or after the flip. A
client buffer the display refuses leaves its copies to the composition that
replaces it. A refused composition already drew its own, so they fail.

### Cursor, topology and publication

Each display gets one [cursor image](../../desktop/compositor/Sources/CompositorServer/DisplayPlanes.swift)
in output pixels. Project the hot spot with that display's scale and
clip the image at its edges. Lock and unlock revoke the previous
client's cursor binding and outstanding image read.

The desktop decides what the pointer looks like and where it is, under its
locks, constraints and hiding, and authorizes each output's display to
show it. The display
[arbitrates the cursor plane](../../desktop/compositor/Sources/CompositorRendererLinux/PlaneCursor.swift)
and shows nothing the desktop did not authorize. A frame committed for a
vblank carries the newest authorized cursor, whatever cursor it was asked
with, unless its image holds one. Otherwise the plane commits alone at the
commit deadline of the earliest vblank it could make once the cursor was
due and its last flip had landed, and a pending flip holds it until the
flip lands. That vblank does not move while the plane waits, so a display
thread that wakes past the deadline commits at once, for the next vblank.
A frame that makes that vblank reaches
the display before the deadline. Where the plane would commit at once,
with no refresh predicted or at variable refresh, it waits for a frame the
output expects, at most a refresh from the first change it has yet to show.
That covers a new image and hiding too: a press that starts a drag replaces
the image, and committed alone it would push the drag's first frame back a
refresh. The desktop authorizes the cursor once the input that moved it was
handled, when it knows whether the same input wants a frame.
A cursor-only completion acknowledges no scene damage, client
presentation or copy, and takes no refresh from a frame. It dates the
output's [timeline](#frame-opportunities) as a frame's does. The cursor
channel has no image notifier, so on the NVIDIA observation path its
presentation is the receipt.

Where the plane cannot take the image, or refused it, the output's frame
repairs both cursor bounds and blends the image before color conversion,
and the desktop asks for frames until the image holds the cursor it
authorized. Image generations never repeat, so a refused image never
returns to the plane. The retained scene stays
cursor-free. A capture that includes the pointer takes the latched image
once and freezes it with the copy.
Composition and capture draw the pointer from one texture, converted and
uploaded when the image changes and never per frame.
Returning to the [plane](../desktop/compositor/direct-scanout.md#hardware-cursor-plane)
requires a validated replacement of the primary image.

The [topology owner](../desktop/compositor/shell-agnostic-compositor-architecture.md#outputs)
applies one change at a time, and the desktop runs while it does. Other
outputs keep showing frames. An output being replaced asks for none until
the change ends, and then repaints. The owner
keeps output-management edits tentative across a pending flip. Device
validation and submission share a full [atomic proposal](../desktop/compositor/direct-scanout.md#stage-3--promotion-offer-and-answer).
Only application changes the advertised layout. A cleared modeset
buffer establishes no client timing or session-lock evidence.

The [clock](../../desktop/compositor/Sources/CompositorServer/PresentationClock.swift)
is idle, armed for a deadline, composing a request, waiting for credit
or awaiting completion of one accepted submission. New demand, timers
and suspension are independent. A failed request restores the demand it
took at latch. A blocked output waits for the credit its
request lacked, and one whose scene could not be published waits for
room. A rejected commit or failed attempt gets up to two automatic
retries at least one refresh apart. After that, new content, input or
output recovery can restart it. Another output can present and sleep
independently.

The [render loop](../../backends/skia/Sources/Renderer/render/RenderCoreFrameRecording.swift)
takes one checked Sendable [publication](../../frameworks/rendering/Sources/RenderModel/RetainedTreeStore.swift)
before checking readiness. It holds the revision, sampled presentation state,
roots, session-lock authority, changed identities and transient damage.
The scene's owner makes every publication, and the render core never reads
the tree. Each publication carries only the damage since the one before,
so the core adopts all of them in order, including one whose work it then
refuses. The desktop publishes for each frame request and window copy, and
marks a revision presented once at least one display exists and every
binding has accepted the revision or proved its contribution unchanged.
A host whose scene and renderer share the main actor does both
through a [scene publisher](../../backends/skia/Sources/Renderer/render/ScenePublisher.swift).
[Layer pages](../../frameworks/rendering/Sources/RenderModel/LayerTable.swift)
share unchanged records. [Ordered child pages](../../frameworks/rendering/Sources/RenderModel/LayerOrder.swift)
split on insertion and preserve order independently of layer identity.
The publication owner gives each tree a stable source identity. A new
source requires fresh compilation even when revision numbers match.
Apply a delta only to its named base. For a skipped base compare detached
pages in both directions, including removals. Shared pages end the search.
The compiler holds one complete revision and no queue of old indices.
The owner tracks active animations and modified records as it writes.
For multiple outputs, the [demand index](../../frameworks/rendering/Sources/RenderModel/Planning/FrameDemand.swift)
retains layer IDs and host relationships per target. Before publication
drains the changes, compare the affected branches with their former
coverage. Include shadows and reachable motion. Rebuild for a changed
target or lock composition. An unchanged output can advance only from an
accepted baseline covering its last change. This acknowledgment produces
no client, scanout or storage event. Hidden finite motion has a lifecycle
deadline even when no output needs a frame.
The renderer keeps GPU handles and client obligations outside
the publication. A detached output or changed lock generation invalidates a
prepared frame. Layer capture is unavailable while locked.

The [storage owner](../../frameworks/rendering/Sources/RenderModel/SnapshotStorage.swift)
accounts for shared layer, binding and order pages, animation and region arrays,
paint payloads, coverage indexes, shader sources and image descriptions.
Binding leaves store plain handles. A detached leaf copies at most
sixteen names and links directly to the ledger entries of its paintings
and textures. The first use pins the resource. Multiple layers or pages
can point to that same entry. Only the last release drops the pin.
An output can keep the names for comparison after the publication
lease returns. Those names alone hold no resource references.
A retained native Swift array keeps its storage identity valid until the
owner removes the accounting entry. A shared page contributes one charge
and one set of child edges regardless of reader count. Each revision
also pays for its publication metadata. The compiled baseline and prepared
outputs retain the same lease. A successful recording transfers the
necessary GPU references to submission ownership.

A reader can return the last lease from any executor. Its only action is
to return root links and signal a waiting publisher. The publication owner
follows those links directly, dropping payloads and queuing child links
when the last incoming edge retires. Routine reclamation handles up to
128 edges per turn by default. Before admission the owner can reclaim
up to the larger of that batch and twice the last capture's edge count.
Outstanding reclamation counts against the byte limit. Four live
revisions, with one more for each display after the
first and each renderer after the first, or 256 MiB of retained payload stop
admission before draining changes. The byte threshold is a high-water mark. One
admitted scene may cross it, so an oversized current scene can still draw.
The next attempt waits for returned credit and drops a disposable compiler
baseline if needed. Keep edits in the authoritative tree, including damage
and completion obligations. Web checks credit before acquiring the canvas
texture and requests another animation turn when blocked.

Replayable paint pins its registry entry and effect sources. A revision
captures the descriptions of referenced images independently of resident
textures. Replacing bytes under an existing handle cannot change a held
reader's description. A file description still requires the file to be
available. A captured render texture is device-only and becomes unavailable
on loss, even if the original client is still present. A client surface
identifier can use only content covered by a live buffer commitment.
Publication grants no additional use and cannot postpone a release fence.

Distribute damage to every output before any can skip a render. Each [binding](../../frameworks/rendering/Sources/FrameExecution/OutputPresentationLedger.swift)
unions changes in layer-local coordinates until it offers a frame that
repairs them. An output projects these changes through every appearance of
the layer. Missing a delta base or exceeding the live layer count requires
full repair. The offered frame takes its damage along: acceptance retires
it, and a refusal returns it beside what changed since. An answer names the
binding generation. Detach drops that history. Producer completions wait
for every remaining binding.

The [ordered plan](../../frameworks/rendering/Sources/RenderModel/Planning/RetainedPlan.swift)
uses the walk's layer positions for both drawing and repair when each
layer appears once. A clipped layer keeps an empty slot. Repeated layers
require separate appearances, so the ordinary walk keeps their individual
drawing keys. Repair and encoding read the same command geometry.
The [frame's resource summary](../../frameworks/rendering/Sources/RenderModel/Planning/FramePlan.swift)
keeps partial paint history by layer. Two layers showing the same paint
may have reached it from different earlier images. A repair uses the
history of the first layer it draws for that paint. Each new frame
replaces the history without rewriting commands to clear an old change.

A binding also remembers which decoded pictures it has shown, by the
context that held them and that context's own count. Each context counts
from the start, so everything a replacement holds is newer than anything
shown before it. A picture that arrives after a replacement repaints the
outputs that lack it.

A texture holds what was recorded into it only once the recording that
carries the upload or the drawing is submitted. The
[frame driver](../../backends/skia/Sources/Renderer/render/FrameDriver.swift)
alone turns recorded work into a recording, and tells every owner of
recorded content whether it was submitted. An owner keeps no texture from
a recording that was not: decoded images return to awaiting upload and
are uploaded again within the frame's budget without another decode, and
paintings are drawn again. A frame that is not submitted leaves its
composition to take full repair. Client buffers upload through their own
transfer queue and are unaffected.

A submission that leaves its Graphite context unusable
[replaces](../../backends/skia/Sources/Renderer/render/RenderCoreBringup.swift)
the context and its frame driver on the same device. The core discards
the recording, waits for the queue, withdraws each undecided offer and
fails the copies that frame carried. Whatever completed submissions
retired is released then. The device keeps every client surface's
import and uploaded texture, with its pixels and pending acquire, and the
core what each surface shows, since neither belongs to the context. No
window goes blank and no client commits again. Renderer textures are
rasterized again from the retained tree, and every output repairs
completely.

Skia's device-lost report, a submission that fails on a lost context or
a wait on the queue that finds it lost [stops the core](../../backends/skia/Sources/Renderer/render/RenderCoreBringup.swift)
once: it discards the recording, waits for the queue, withdraws each
undecided offer, fails every copy and drops its frame driver, so it
admits nothing more, then tells its owner. The compositor's
[renderer](../../desktop/compositor/Sources/CompositorRendererLinux/CompositorRenderer.swift)
then replaces the device in the same core, after the turn that found it
lost. It creates a device on the same render node, which must sample
the client layouts the lost one did, and keeps the scene, geometry,
color spaces and lock. The presenter imports each display buffer again
from the same GBM object, and the memory a display on another device
reads as the destination of its copy, so every display keeps its
framebuffer and shows its last frame until the next one. Each client
surface shows again what it showed last: a buffer its client still holds
is imported again with the same attachment, which keeps its release
authority, and an image the client uploaded is transferred again in
full from the staging it was uploaded through. No client commits again,
and no output changes mode. Staging, and the memory a display on another
device reads, belongs to no device: each device imports the memory it
uses and keeps that import, so the lost device goes with its imports
once its replacement draws, and the replacement reads the same memory.
Each output repairs completely. A device lost a fourth time within a
minute, or one whose
replacement fails, stays lost; the compositor then exits and the session
starts it again. Until then no client buffer the lost device held is
released.

A device that stops without reporting a loss is not replaced: no
timeout finishes its work, so nothing that work uses can be released or
reused, and a wait for it may never return. Work the core submitted, a
read or a copy that goes unfinished for ten seconds [stalls the core](../../backends/skia/Sources/Renderer/render/RenderCoreCapture.swift),
which fails every copy and read and takes none after them. The desktop
watches the [renderer's and the display's threads](../../desktop/compositor/Sources/CompositorRendererLinux/OwnerThread.swift),
each busy from the start of the piece of work it runs until it sleeps,
and gives up one that spends ten seconds on one piece, as a driver call
that never returns keeps it. Either way the compositor gives up that
owner: the display disables the outputs if it still answers, every
client is disconnected, and the process ends without ending the owner
and without exit handlers, which could call into the same driver. The
kernel takes the devices back, and the session starts the compositor
again.

Vulkan leaves memory exported from a lost device undefined. The staging
is host memory, which drivers keep across a reset, so an image read from
it again is the one its client sent. The fixture that loses the device
through Graphite's fault leaves the device's memory intact, so it shows
replacement and restoration, not what a real loss leaves.

Each [image queue](../../backends/skia/Sources/Renderer/render/ImageDecodeQueue.swift)
reserves at most 256 generations and 512 MiB of logical input and raster
storage. Count a source's bytes and the bounded target, allowing eight
bytes per encoded target pixel and four for raw input. Measure immutable
base and gain-map spans before publishing. Reject a result that cannot
fit the remaining credit. The condition protects admission, cancellation
and retirement. Never call a decoder or wake the renderer under it.
The render owner keeps credit through deferred upload and recording
discard. Submission, eviction or terminal disposal releases it.

The [manager](../../backends/skia/Sources/Renderer/render/ImageResourceManager.swift)
can hold 256 further handles in order without copying source data.
Try up to 16 per drain. A capacity wait depends on retirement. A full
waiting list produces one `limitExceeded` terminal result until explicit
retry or replacement. The queue budget excludes registered source storage,
decoder scratch, file reads and resident GPU textures. It cannot predict RSS.

A decoded picture without room on the device waits, and every frame tries
it again first. Only a picture larger than all that images may take ends
as `limitExceeded`. Those that wait hold at most half of the queue's
generations and half of its bytes, so others still decode. The rest give
up their pixels and are decoded again once the waiting ones are uploaded.

The [composition planner](../../frameworks/rendering/Sources/RenderModel/Planning/FrameComposition.swift)
walks from the repair back through the scene. A backdrop restores the
need for everything it samples. An opaque operation ends that need only
on whole pixels inside its coverage. A rounded client, background or
painting can hide content through its interior while the curved edges still
need that content. A painting hides what lies beneath it when one opaque
color reaches all of the pixels the painting is
[placed over](../../frameworks/rendering/Sources/RenderModel/Planning/PaintProduction.swift).
An XRGB shared-memory image provides opaque pixels by its import format.
Recheck every attachment and require full effective opacity.

The planner lists what every draw shows as disjoint pieces of whole
pixels inside the output and the repair. Encoders, coverage accounting
and validation read that list and never intersect a clip themselves.
An opaque area above splits a draw into pieces around it. Up to four are
always worth it. Beyond that, each one more has to leave out at least
64×64 pixels, or the draw goes through within the original repair. The GPU
draws every planned pixel, so nothing later makes up for one that could
have been left out. A large shadow's band and its
flat middle are separate pieces, and the middle is marked as one color.
Each piece keeps its operation's whole
[source mapping](../../frameworks/rendering/Sources/RenderModel/Planning/SourceMapping.swift).
A mapping with no source rectangle shows all of the image. One whose
rectangle is empty shows nothing. A backdrop's pixel reads and writes come from one
[dependency record](../../frameworks/rendering/Sources/RenderModel/Planning/FramePlan.swift),
which culling, damage, direct scanout, composition and the filter's own
steps share. Initialize the repair with a clear unless its first
draw is a solid fill or style background that covers the entire repair
unconditionally. Keep the clear for external images even with opaque
coverage, since a texture lookup can fail.

How much a rounded mask covers of a pixel follows from the mask and the
pixel [alone](../graphics/rendering-architecture.md#pixel-contract), so no
repair, cover or content edge changes a
[corner](../../desktop/compositor/Tests/CompositorRendererLinuxTests/RoundedMaskPixelTests.swift).
The [lowering](../../frameworks/rendering/Sources/RenderModel/Planning/PlanEmit.swift)
clears float error from two places: the mask of a layer at rest, and the
edges of a client's source rectangle where its content is not cut. Such an
edge is exactly the buffer's. Judge whether the two edges meet in display
pixels, never in the buffer's: under magnification a hundredth of a buffer
pixel can be all a clip shows. Every other source coordinate stays where the
clip or the client's crop put it. The
[mapping tests](../../frameworks/rendering/Tests/FramePlanningTests/TextureMappingTests.swift)
state what each part of the display samples by hand, since the control
redraw shares this lowering.

For a partial repair of a retained output, the planner can split off
unchanged bottom draws. Keep an image of them only where it spares the
frame at least a million drawn pixels beyond the copy it is read with,
which is what [adding to it costs](../graphics/render-benchmarking.md#rules-learned).
Each step of a filter [counts as a million more](../graphics/render-benchmarking.md#rules-learned),
but only a filter that every such frame repeats: a clear blur, or a material
whose samples a later one overwrites.
Stop at the first changed appearance or unsupported source. Fills, styles,
shadows, paintings and client images with known revisions and settled
acquires can participate. So can a backdrop, together with all that it
samples. Where one is above the split, the split moves down to its source:
a window whose glass samples what lies behind it is in the image with its
glass or not at all. A backdrop above the split samples the reconstructed
scene in order. Each client appearance keeps its operation index through
culling. Only draws actually sampled count as reads for submission and
release, even when the same client appears twice.

The [group image](../../frameworks/rendering/Sources/FrameExecution/RetainedGroup.swift)
holds working pixels independently of accepted output history. Its key
includes the ordered drawings, their backdrops and paintings, client and
picture revisions, target, topology, color range, device and lock
generation. Read the image only where the foreground leaves it visible or
samples it. Rebuild missing pixels from the bottom, then replace those of the
repair from the image before drawing the foreground. A filter samples the
stack as it is before its backdrop, which the finished image does not show.
Draw what it samples from the bottom again, and count those pixels as valid
only where the whole stack was drawn over them. All materials of an output
share one image of what they filtered. Draw the frame without the group
image where filtering for the stack would overwrite what a material above it
still uses. Publish validity only on successful submission. Bound fragmentation by
redrawing the repair or forgetting coverage. Never fill gaps in the
valid region by rounding out. Drop the image on lock transitions, output
removal or rejected presentation. The recorder orders writes and reads
and retains submitted references through retirement.

Each device holds at most one optional image with a 64 MiB limit on logical
color storage. Another output draws normally until the slot ages out
after 60 frames without use. Replay the ordinary plan when allocation or
a required input fails. That limit excludes internal GPU padding,
scratch and resources retiring from earlier submissions.

[Image storage](../../frameworks/rendering/Sources/FrameExecution/ImageStorage.swift)
accounts for the images one renderer makes on its device: paintings,
the group image, what each output shows and what it filtered for its
materials, client snapshots, decoded pictures, the pointer, the final
pass's tables, what a copy or a readback is drawn into, and the scratch of
a layer copy or a pointer blend.
An image takes its bytes from admission until the device
finishes the last submission that may read it, so an image and its
replacement both count while they overlap. The budget is an eighth of the
device's memory, between 256 MiB and 1 GiB, and the ceiling is half of it.
Paintings, the group and the filtered image can be drawn again. They give
way when an admission would exceed the budget, the cheapest to rebuild
first and then the one read longest ago. An image that the recording or
an unfinished submission reads never does. An optional image is refused
beyond the budget and the frame is drawn without it. A required one may use the space
up to the ceiling. The ledger counts logical pixels. It leaves out client
and display buffers, the memory a readback arrives in, the tables a
pipeline warm-up draws with, and what Graphite allocates for itself, such
as a filter's intermediate images and the textures it keeps for reuse.

Making an image has three outcomes: it was made, no device or limit
would ever allow it, or there is no room for now. Only the second is
remembered against the content, until that changes. For the third,
whether the ledger refused or the device had no memory, the frame ends as
`exhausted` and nothing of it is shown. Its output keeps its damage and
its demand. A recording that Graphite cannot complete counts as the third
too, since it gives no reason. A copy without room fails alone and the
frame goes on.

The ledger then runs short for the next 60 submissions. Meanwhile a
changed painting is drawn whole, so the image it replaces can give way to
it instead of being kept to draw over. If the device itself had no memory,
every idle image that can be drawn again goes, along with what Graphite
keeps for reuse. Nothing announces that memory is free again. The renderer
therefore [wakes its host](../../frameworks/rendering/Sources/FrameExecution/ShortageRetry.swift)
for another try after 4 ms, then after twice as long each time, up to a
second. A frame whose required images exceed the ceiling on their own
stays refused until its scene changes.

Every host, the compositor included, passes its system's memory pressure to
its renderer, which then lets go of every idle image it can draw again and
of what Graphite keeps for reuse. It does so only where the GPU draws from
the system's memory. A device with memory of its own would give the system
nothing back and pay for the redraws. The images a renderer reports in
`swift.bitmeadow.renderer.image_bytes`, `image_retiring_bytes`,
`image_evictions`, `image_refusals` and `image_shortages` show what the
ledger decided.

The [frame graph](../../frameworks/rendering/Sources/RenderModel/Planning/FrameGraph.swift)
orders every pass of one recording: the group image, the scene and its
filters, then the pointer, the conversion, the display's image and copies.
Each write makes the image's next version, which keeps the last one's
pixels outside the written region. A pass reads the newest version and
names the paintings and imported images it samples. A painting
names the decoded images its commands draw, whether a pass draws it in
place or its texture is made first. Each image
states its bounds, the color range it must hold, where it shows the frame
beforehand, and where a display, a copy or a later frame needs it
afterwards. Dependencies and last readers follow from the versions.
Walking back from those needs gives the pixels of each write that reach
one. A write that a later one replaces first reaches none, and a graph
that holds such a pass is invalid. An encoder draws no pixel outside the
region its pass names.
A frame drawn into the display's image writes no composition. One drawn
over a scanned-out client relies on nothing either image held and leaves
neither whole.

Each copy has an image, a repair and passes of its own. It names the
output's pixels it shows, those it samples to scale them, and the pointer
drawn over it. The same passes copy a frame as it is composed, what an
output already shows, and layers drawn for the copy alone. The renderer
makes every destination before the graph, so a copy that cannot be made
never enters it. A copy that cannot be drawn fails without costing the
frame, and its destination stays alive until the GPU is done with it.
[One report](../../backends/skia/Sources/Renderer/render/RenderCoreFrameCopies.swift)
follows a copy from request to retirement and gives its consumer one
outcome, or none once cancelled.

A copy drawn into a client's own image is given to the client's queue by
the frame's own submission, and reported once the display has taken the
frame. A device that is lost fails every copy it had not finished. The
copies the GPU finished complete in the order they were drawn. Writes into
clients' memory run side by side and complete as they finish.

The driver settles what the composition and the acquired image lack
before it resolves a resource or records a pass. The acquired image can
lack more than the last frame changed. A frame drawn straight into it is
then planned again for that repair, from what the frame was prepared from
and nothing newer. Settling consumes the image's history, so a frame
dropped afterwards costs a full draw and never shows old pixels.

Every attempt at a frame has an identity from the moment an output asks
for one: its renderer, a number and the scene revision it is to show.
[Frame records](../../frameworks/rendering/Sources/BitmeadowRendering/FrameRecord.swift)
follow it in applications and the desktop alike. An attempt ends once,
as accepted, unchanged, blocked, refused, withdrawn or failed. If its
work reached the GPU, a context and serial name the submission, which
also completes once: the device was seen to finish it, or its context
went first and nobody will know. Ending and completion come in either
order, and neither implies the other. The end names the submission again,
or says that the attempt made none, so a lost report never reads as a
frame that needed no GPU. The
[recorder](../../frameworks/rendering/Sources/FrameExecution/FrameRecorder.swift)
hands out no attempts without a listener or a system trace, and a frame
draws, submits and ends the same either way. It is the one reader of
the GPU's timing, so the Android and Windows hosts listen to the records.

A presenter reports what became of a submission on screen under the same
context and serial, in the terms of its own platform. The desktop's
display receipt adds the output generation and display submission. A
Wayland application's receipts add the buffer use, the outcome of the
surface commit and the compositor's presentation feedback.

The renderer reports the chosen composition against its context and
submission serial. Graphite assigns each observed recording its own ID
and numbers Vulkan passes at command insertion. Capture labels and timing
queries use those same identities independently. A planned draw has no
one-to-one correspondence with a Vulkan pass. Keep elapsed query results
on the [completion report](../graphics/render-benchmarking.md#frame-inspector)
until an independent clock reference establishes execution times.

A frame names the images that serve as its composition, display target,
pointer blend, retained group and filtered source. A resource number follows
an image over its lifetime. Its role belongs to the frame. The composer
numbers its images apart from Graphite's surfaces. These names neither own
images nor establish what a shader sampled.

A [frame composer](../../backends/skia/Sources/Renderer/render/FrameComposer.swift)
draws every frame, on [Vulkan](../../backends/vulkan/Sources/PaintingVulkan/VulkanFrameComposer.swift)
or [Metal](../../backends/metal/Sources/PaintingMetal/MetalFrameComposer.swift).
Graphite draws what frames sample: text, curves and the pictures and effects
in a painting. Each device orders those paintings before the frame that reads
them, without a wait on the CPU. An output's
composition is sampled where it lies, by the conversion for its display, the
copies and the blend of a software cursor, which goes onto an image of its
own. All of these belong to the frame's one submission. A
[material](../graphics/rendering-architecture.md#backdrop-materials)
samples the composition in the first of its steps, which end in the half size
that the output keeps, and only the last step writes the composition again.
Its reads include pixels outside the damage. A frame runs the steps for what
that image lacks, and none where it lacks nothing. The images of the smaller
sizes stay for later frames, and every material of a frame goes through the
same ones in turn.

An application window keeps no composition while its frames need none.
Each frame draws into the buffer the compositor will read and
repairs what that buffer lacks, which its
[history](../../frameworks/rendering/Sources/FrameExecution/FinalPassHistory.swift)
tracks across skipped buffers. A conversion, a copy or a backdrop reads the
composition, so such a frame draws into a kept image, whole the first time.
The image stays until 60 frames in a row could do without it. Returning
to the buffers costs no full draw. A backend allows this through
`PresentationBackend.holdsComposition`, only for images that keep their
contents and hold the frame's colors. Kept images and buffers share the
`BGRA8` and `RGBA16F` formats, so the warmed pipelines draw into both.

A failed recording, finalization or presentation invalidates the affected
composition. A copy of what the output shows waits while that composition
holds a frame its display has not answered, and fails once those pixels are
refused. The last accepted direct source remains available until its replacement
succeeds. Returning to composition requires full repair. See the
[presentation failure cases](../desktop/compositor/compositor-hardware-qualification.md#presentation-failure-cases).

The [lock gate](../../desktop/compositor/Sources/CompositorWaylandRuntime/SessionLockGate.swift)
tracks the exact composed submission on each live binding under the
active lock generation. Only its flip establishes coverage. A VT switch
invalidates pending coverage. Confirmed topology application replaces the
participant set, including when the last display is disabled. An unknown
inventory cannot acknowledge a headless lock.

Only an unlock from the client holding the lock disarms the gate. It
outlives that client and the compositor itself:

- Every frame copy carries the lock generation it was asked for under. A
  frame restarted from a scene published before the lock leaves the copy
  for the next frame.
- The compositor reports each lock and unlock to the supervisor before any
  client hears that the session is locked. A compositor replacing one that
  died locked arms the gate before its outputs attach.
- The compositor tells each shell it admits whether the session is locked.
  A replacement shell takes the lock over, unless another client holds it.

A Wayland client Bitmeadow renders, the shell and every Linux application,
allocates and commits its own buffers; Vulkan's Wayland WSI is not used:

- **The client chooses the buffer.** Open the compositor's main render
  node and match Vulkan and tranche targets to that GPU. From first map,
  GBM requests rendering and scanout together, even for a window without
  a scanout tranche. Restrict explicit layouts to those available for
  composition and Vulkan render-target import. Allocate `ARGB8888` for
  standard output or an encoded SDR preference, `ABGR16161616F` for
  extended output. Refuse an unsupported range. Import a duplicate of
  the single backing descriptor once per slot and retain the GBM device,
  buffer and original descriptor alongside the image. The composer draws
  the scene or its conversion into that image. Private producer images
  retain their own allocation and release contracts.
- **Opaque coverage follows the rendered frame.** A managed application
  root declares its logical viewport only with full surface opacity and
  a guaranteed opaque result. Source-over preserves the accumulator's
  opaque clear. A replacement blend with unknown alpha or a backdrop
  loses the guarantee unless the final pass writes alpha one. Update or
  clear the region with the corresponding surface state. Unmanaged
  surfaces and shell roles inherit no hint.
- **Explicit synchronization, one timeline per buffer.** A buffer's acquire
  and release points alternate on its own syncobj timeline. A timeline is
  one counter, so a later point signaling implies every earlier one: a
  timeline shared by several buffers would report a buffer released when
  the next frame's rendering ends. A buffer returns to the pool only when
  its release point signals; while none is free, the client waits on the
  held release points' eventfds. Prefer `linux-drm-syncobj-v1` whenever
  the compositor advertises it. Eventfd callbacks wake the host from a
  worker even when the main actor is busy.
- **Wayland Vulkan lifetime.** The frame's submission releases the
  DMA-BUF to the foreign queue family in GENERAL layout before signaling
  the export semaphore. Compositor release governs reuse. Independently,
  each submission retains its image and semaphore until the device reports
  completion, even when a resize retires the entire pool.
- **DMA-BUF reservations on other compositors.** Without the Wayland
  syncobj protocol, keep the per-buffer timeline local. Import the
  producer sync_file into the DMA-BUF as a write before commit.
  On `wl_buffer.release`, export the reservation for the next write
  (all outstanding reads and writes) and import it at the pending
  release point. A protocol release alone cannot permit reuse. Fail
  closed on transfer errors. A discarded, uncommitted frame needs only
  its producer point. Both paths use the same image pool and wakeups.
- **One commit carries the frame:** the buffer, its damage, any protocol acquire and
  release points, the frame clock's frame callback and feedback requests,
  and the surface's color description.
- **Reallocation never reuses a held buffer.** Keep at most three slots
  including outstanding releases across generations. Reuse a compatible
  extent, format and modifier across preference or flag changes. Retire
  incompatible slots until their releases signal. The compositor logs a
  buffer committed while it still holds the buffer's last release point.
- **Every attachment retires independently.** The protocol owner keeps
  release callbacks and the explicit point with one committed use.
  [Plane, import and copy readers](../desktop/compositor/direct-scanout.md#buffer-lifetime-and-deferred-release)
  share its lifetime. Submission, replacement of a surface ID and
  cancellation of copy delivery cannot end a read. Shared buffers receive
  one release after the last use. SHM storage can return as soon as the
  snapshot has finished reading it.

On Android, the application host presents directly to an `ANativeWindow`
through a Vulkan swapchain. No supported path copies a full framebuffer
through CPU memory each frame.

### Output color

Every color is tagged, converted once, and quantized once, at the edge of
the display. Composition runs in the working space the
[graphics contract](../frameworks/ui/bitmeadow-ui-graphics-contract.md#color-gradients-and-compositing)
defines, extended sRGB, and each output's final pass converts it to what the
display shows. This is the macOS model as it shows on desktop monitors:
ColorSync converts every window into each display's profile, and extended
sRGB carries wide-gamut and EDR values.

- **Plane qualification.** On an unidentified display driver, bypass
  primary-plane conversion explicitly and use the final shader. On
  `nvidia-drm` convert only where the CRTC encodes. Qualify conversion
  independently of [storage eligibility](../desktop/compositor/direct-scanout.md).
  A plane that accepts a program can still produce a visible cast.
- **Characterized outputs.** Each output's `OutputState` carries its
  `OutputColorState`: primaries and white, transfer function, luminance
  range, link depth, and source. It comes from the EDID, parsed with
  `libdisplay-info`, or from the configuration's `color_profile`, an ICC
  profile characterized through `lcms2` and named by connector or by make,
  model, and serial, which overrides the EDID. An output with no usable data
  is sRGB at 80 cd/m², the state under which the final pass is the identity.
  `outputs[].hdr` runs a display and connector that support HDR10 in BT.2020
  and PQ with SDR white at `outputs[].sdr_white`, signaling `BT2020_RGB` and
  an `HDR_OUTPUT_METADATA` infoframe; an output that cannot names why as its
  HDR error and stays SDR. `nucomp msg outputs` reports each output's color.
- **One final pass per output.** The compositor composes into an `RGBA16F`
  accumulator, and one shader writes the scanout buffer from it: decode,
  one matrix to the display's primaries with Bradford adaptation and night
  light, fit the display's headroom keeping hue, encode with the display's
  transfer function, tone curves, or a LUT profile's 33³ cube, apply the
  `wlr-gamma-control` ramp, and dither with blue noise to the target's
  depth. Night light balances white as a display does, scaling each of the
  display's linear channels to a black body's white. `FinalPassParameters`'
  CPU evaluation is the shader's reference. The CRTC's legacy `DEGAMMA_LUT`,
  `CTM`, and `GAMMA_LUT` stay identity.
- **Repair each scanout image from its own last submission.** The
  same-device DRM pool keeps the final shader's output in Vulkan's
  general layout across reuse. Each submission returns the image to
  that layout before signaling its KMS fence. The reservation still
  waits for both GPU and display retirement. Accumulate the bounds of
  intervening changes, including composed cursor damage, for each
  initialized slot. Sample and dither in absolute output coordinates.
  Only a successful submission establishes contents. Rejected frames
  invalidate the accumulator and force full repair on the next draw.
  Redraw in full on unknown history, full damage, modeset, return from
  direct scanout or a change of conversion. A copy into a display without
  a GPU retains its full draw. Capture continues to read the cursor-free
  accumulator.
- **Scanout depth follows the link.** `ABGR2101010` when the link carries
  ten bits and plane and renderer share the layout, `XRGB8888` otherwise; a
  connector's `max bpc` is set to its top. HDR10 scans out ten bits only.
- **Exact or converted by the plane.** A client buffer scans out directly
  when its color space is what the output scans out and its content fits the
  display, or when the primary
  plane's color pipeline performs its conversion. The compositor sets
  `DRM_CLIENT_CAP_PLANE_COLOR_PIPELINE` and reads each primary plane's
  pipelines; a buffer's conversion is a decode, one matrix, and an encode,
  and a plane takes it only when every buffer color stays inside the
  display's range and no step needs the shader. A solver maps the
  stages onto a pipeline's curves, matrix, and LUTs, a LUT computed through
  the inverses of the fixed curves around it; a pipeline it cannot fill
  leaves the buffer composed. The same plane converts the composition
  itself when the frame is all sRGB and the scanout carries ten bits or
  more, and the final pass then writes sRGB values. The planes use the
  upstream interface alone.
- **On NVIDIA the CRTC encodes.** Its planes have no table for encoding
  RGB. The plane decodes and applies its matrix, and the CRTC encodes for
  the display through the driver's
  [logarithmic output table](../desktop/compositor/compositor-hardware-qualification.md#logarithmic-output-table).
  The table depends on the output alone. Frames already in the display's
  own space pass through it too, decoded by its inverse, so it stays while
  frames change between converted and unconverted. The cursor plane blends
  in linear light before it, so the cursor's image is converted to look as
  a frame's blending does; one it would show wrongly over more than an edge
  is composed. LUT profiles compose.
- **HDR10 runs through the same curve.** Linear one is SDR white on the plane
  and in the cursor, and the table's range reaches 10,000 cd/m². The plane's
  table holds no more than one, so a multiplier after it restores what is
  brighter. Floating-point buffers take NVIDIA's chain for them, which holds a
  matrix alone, so only linear ones convert.
- **Convert only content the display can show.** A client declares its
  content's peak as its light level or its mastering display's luminance.
  Content within the display's headroom goes to the plane, exact or converted,
  without the roll-off that makes room for brighter content. Brighter content,
  and HDR content that declares nothing, is composed and fitted.
- **Leave no color program behind.** The kernel keeps a plane's pipeline and
  the output table after their program ends. Commit both on every frame,
  neutral where unused, and clear them when the session gives up its
  displays. NVIDIA's driver keeps a pipeline's tables behind its own plane
  properties once the plane is off, and applies them for the next desktop.
  Clear those too, as a client without color pipelines, the only one it
  takes them from. After a compositor dies and the session ends, the
  supervisor starts it once more to clear its displays.
- **Clear before asking for a session switch.** logind revokes the device
  before it reports the switch. On Ctrl+Alt+F1 to F12 the compositor stops its
  frames, clears the color programs under the last one, then asks the seat.
  If the seat stays, each output presents again with its colors. A switch
  that something else starts leaves the output table set until the session
  returns or ends.
- **Clients describe their buffers.** `wp_color_manager_v1` version 3 and
  `wp_color_representation_v1` tag each surface's buffers, latched with its
  commit; an untagged surface is sRGB. Parametric descriptions decode with
  reference white at one; ICC descriptions are read by skcms. Each output
  publishes its description, and a surface's preferred description is that
  of its output with the largest scale. Bitmeadow's window client renders
  sRGB, or extended sRGB for content beyond it, and leaves the conversion
  to the compositor, so a color is converted once. While a window's
  feedback offers it layouts the display can show directly, it renders
  through its own final pass to the preferred description, when that is an
  SDR space the pass encodes, and its buffers show unconverted. It reads
  its display's headroom into `WindowScene.displayHeadroom`.
- **Alpha reads as its client declares.** The working space holds encoded
  colors times alpha, which is what an undeclared buffer holds. A client can
  declare straight colors, or light multiplied by alpha before encoding. The
  image keeps its pixels, and each draw multiplies them as the working space
  does, in the buffer's own color space. Scaling a straight image blends
  neighboring pixels' colors before their alpha, so a transparent pixel's
  color can show at an edge. A cursor read from shared memory converts on
  the CPU as sRGB.
- **Video decodes as its client declares.** An `NV12` or `P010` buffer is
  sampled through a Vulkan YCbCr conversion built from the coefficients,
  range and chroma location latched with the commit. The result is R'G'B',
  which the surface's color description then reads like any other buffer. A
  client that declares nothing gets BT.709 at limited range. A declaration
  that does not fit the buffer's format is a protocol error at the commit.
  The two chroma locations on the last row a sample covers have no Vulkan
  equivalent and decode as if halfway.
- **A plane decodes video before it converts.** NVIDIA's plane pipelines
  start with a matrix that replaces the driver's own decoding, so the
  compositor programs the declared one there. A plane without color
  pipelines decodes by `COLOR_ENCODING` and `COLOR_RANGE`. The kernel hides
  both from a client that enables pipelines, so the compositor enables them
  only where a plane has one. A device with pipelines but no such matrix
  composes video. The plane places chroma itself, whatever location its
  client declares.
- **Capture reads the working space.** A capture reads the composition
  before the final pass, so it does not depend on the monitor's profile; a
  writeback capture reads what the display is sent.
  [DRM color debugging](../desktop/compositor/drm-color-debugging.md) describes both.

### GPU pipelines

No frame waits on a GPU pipeline compile:

- **Made on a worker.** Whenever a render core brings up a device, in the
  compositor, the shell, and every app,
  [`PipelineWarmup`](../../backends/skia/Sources/Renderer/render/PipelineWarmup.swift)
  makes the composer's pipelines on a worker thread. It then draws a catalog
  of what paintings commonly draw on a Graphite recorder of its own and snaps
  it unsubmitted, which compiles those pipelines into the context's cache. A
  frame that finds the warm-up running waits for it.
- **Material storage.** The images a material blurs through are rounded up to
  steps of 64 pixels, so one that grows or moves by fractions of a pixel
  allocates nothing new most of the time.
  [Images that later frames reuse](../../frameworks/rendering/Sources/FrameExecution/KeptImages.swift)
  go once 60 frames in a row do without them, or when memory is short.
  On unified memory, Metal releases the composition and blur pools
  between frames before storage eviction. Pending slots retain resources
  through completion. Their residency sets cover the records and textures
  they reference, while the layer supplies drawable residency. Wait for
  painting dependencies before sampling. Store pass outputs, load only
  needed prior contents and discard or clear on full replacement.
- **Coverage.** The composer has few pipelines, since geometry, opacity, radii
  and color conversions are draw data. A client's video adds some of its own
  when the first frame shows it. A common draw that paintings gain gets a
  catalog entry in the same change. A painting with a curve in it is
  multisampled, which gives every draw in it another pipeline, so the catalog
  is drawn with curves and without. Blends other than source-over, blurs,
  effects and pictures with a gain map are left out and compile into the
  persisted cache when a painting first draws them. The renderer's
  warmed-frame tests and the session tier's kitty pacing test fail on any
  compile a frame waited on.
- **Persisted.** A Vulkan renderer keeps its pipeline cache in
  `bitmeadow/pipelines/<program>-<vendor>-<device>.vkpipelines` under the
  user's cache directory (`$XDG_CACHE_HOME`, or the app's cache directory on
  Android). It stores the cache once its warm-up finishes and when it is
  released, writing a sibling file and renaming it over the cache, so
  concurrent processes each read a whole cache. A context loads its
  program's own cache when the device's driver wrote it, and otherwise the
  newest one that driver wrote for another program: every warm-up compiles
  the same catalog, so on a first login or after a driver update only the
  compositor compiles it, and the shell and each application's first run
  load what it stored. The driver discards a cache another driver wrote.
  Metal keeps none.
- **Counted.** The context counts each compile a frame waited on and the
  renderer logs its label; the compositor reports the count with each
  presentation in `nucomp msg frames`.

Historical warm-up measurements on the RTX 4070 Ti recorded 124 pipelines
in about 1.1 seconds with a cold driver cache and no subsequent compositor
or shell compilation in the kitty tiling scenario. The renderer test
limited the warm set to 256. On an RTX 4090 a second core loaded the
2,019,869-byte persisted cache and warm-up fell from 0.34 to 0.15 seconds.
Recheck these observations when the draw vocabulary or driver changes.

### Presentation clocks

A checked desktop launch binds a [receipt](../../backends/skia/Sources/Renderer/render/DesktopLaunchCheck.swift)
to each candidate submission. The first confirmed presentation wins.
Discarded submissions drop their own copies. Linux resolves the receipt from
the attached buffer's Wayland presentation feedback. macOS requires a
presented drawable with a positive presentation time on the current layer.
For a static scene the display link retries dropped launch drawables
within the first eight submissions.
Windows presents before showing its window, then flushes desktop composition
on a worker and checks the window generation and visibility. This confirms
the composition boundary on Windows without identifying a scanout time.

A capture copies the application's own frame in the same submission.
The render owner polls readback even when animation stops. A worker writes
premultiplied BGRA pixels into the launch directory. The host publishes
the result atomically after both the copy and presentation succeed, in
either order. A launch without capture requires only presentation. The
CLI converts the rows to PNG and owns the directory's lifetime.

Linux delivers surface ticks directly to rendering. macOS runs a
`CAMetalDisplayLink` per visible window on one [Metal thread](../../platforms/apple/Sources/ApplePresentation/AppleRenderExecutor.swift).
A link whose layer has no free drawable puts its update off. The end of an
AppKit transaction can then deliver that update on the main thread. The
presenter skips it, because the next refresh returns to the Metal thread.

Use the current display opportunity when it has no earlier work.
On [Wayland](../../platforms/linux/window-client/Sources/WindowClientRender/FrameTurns.swift)
a still scene leaves the tick for the UI. On
[Metal](../../platforms/apple/Sources/ApplePresentation/MetalLayerPresenter.swift)
the render thread keeps at most one unused update drawable for the
requested UI turn. The UI receives only the target. Its publication
can start rendering to that drawable if it names the same target, the
attachment still matches and the submission deadline has yet to pass.
On Apple platforms, release an unused offer at its deadline even if
the UI never replies. The next update can depend on that slot. Only
an offer waiting for the UI arms a one-shot timer on the render loop.
Consumption, replacement and reconfiguration cancel it. Reevaluate
display demand on reply and expiry so a still window can pause without
another callback. A reply that starts an animation keeps the link active.
A late reply still publishes and cannot consume a newer offer. Submission checks
the attachment again after recording. GPU retirement and presentation
feedback retain their own identities.

An overdue publication gets the next available turn. For a still
scene, keep a fresh UI request armed for the following turn so one late
response cannot put every later response a refresh behind. Independent
motion can sample the last accepted scene while the UI is busy. Neither
owner waits for the other.

Android binds [Choreographer and the render wake descriptor](../../platforms/android/gradle/bitmeadow/src/main/kotlin/cloud/bitmeadow/android/AndroidRenderLoop.kt)
to each view's render looper. During continuous work the looper requests
the next vsync before recording. It cancels that reservation at idle
unless another request arrived during delivery. Its confined JNI arena owns the Vulkan
renderer. The UI looper owns a separate arena for lifecycle and input.
The Android window has no stock app bar. Its surface covers the window.
The UI looper retains the latest visible system bar, cutout and keyboard
edges in pixels. Before layout it converts them with the frame's density
and updates `WindowScene.insets`. Changed edges invalidate root layout.
Applications choose how much space to reserve. Overlapping edges combine
by maximum and leave the surface and input origin unchanged.

The render mailbox keeps one command for the newest eligible generation
and demand, and one replaceable UI target. Replacement revokes the target
without posting a second UI message. Close cancels demand and prevents
late callbacks from rearming the view. Delivery runs outside the mailbox lock.
The [Swift scene](../../platforms/android/Sources/AndroidCore/AndroidScene.swift)
owns content on the UI looper across surface replacement. The process
registers libdispatch's main queue descriptor with that looper once.
Dispatch drains its own descriptor. An enqueued main-actor job verifies
the UI thread before launching the embedded application. Each native
window lease carries its density. Layout and touch divide pixels by that
scale and Vulkan attaches the corresponding logical and pixel extents.
A density change replaces the lease even if the pixel extent stays fixed.
The [view](../../platforms/android/gradle/bitmeadow/src/main/kotlin/cloud/bitmeadow/android/BitmeadowView.kt)
uses Android's asynchronous surface redraw callback during resize.
The render looper completes the redraw after posting a buffer matching
the current lease's dimensions. Revocation and terminal render failure
release outstanding callbacks without claiming a successful post.
Neither looper waits for the other to finish drawing.
Touch and keyboard events reach `WindowScene.receiveInput`. The
[Android editor](../../platforms/android/gradle/bitmeadow/src/main/kotlin/cloud/bitmeadow/android/AndroidEditor.kt)
checks both the current input connection and the Swift text client before
updating marked text or committing it. Stopping the runtime disconnects
the editor before the surface and JNI arena go away.
Scene demand signals the render looper, which
returns the preferred Choreographer target for `WindowScene.runFrame`.
The [application host](../../platforms/android/Sources/AndroidPresentation/AndroidApplication.swift)
publishes the visible roots and visual context at that target. The channel
keeps resources alive across renderer replacement. The UI settles only
the revision the current generation reports as submitted or unchanged.
The render looper samples active animations from the immutable snapshot
at each preferred target. Each presentation copy keeps the snapshot lease
and has its own compilation identity. The UI looper owns the model,
publishes animation lifecycle changes and delivers completions only
after the matching settlement. It can skip intermediate targets while a
retained animation advances independently.

One replaceable publication belongs to the active generation. The
channel accepts a newer revision and signals that generation's eventfd
outside the lock. The [render owner](../../platforms/android/Sources/AndroidCore/AndroidRenderOwner.swift)
takes the snapshot and retained native window together. A newer
publication leaves the in-flight pair intact and needs no surface
reconfiguration. Revocation invalidates future acquisition and presentation.
A submission already in flight keeps its completion fence through discard.
The render looper retires its device without joining from the UI. A close
completion runs on the UI looper after the render arena has closed.

On Windows the [render thread](../../platforms/windows/Sources/WindowsPresentation/WindowsRenderOwner.swift)
owns the Vulkan device, swapchains and a high-resolution waitable timer.
At launch it opens the device and configures the visible windows before
consuming any frame requests. When the device is
lost, the render thread releases every swapchain, replaces the device
and draws the latest scene in full. A window stays hidden until
the display accepts its first frame, so it never shows undrawn.
The window thread reports each monitor’s refresh interval and revokes
obsolete geometry. The [bridge](../../platforms/windows/Sources/WindowsPresentation/WindowsRenderBridge.swift)
keeps the latest target per window and one immutable application scene.
The window thread pumps input and Swift work before running due UI frames
and publishing their roots together. The renderer samples retained animations
while a UI frame is outstanding. If it already submitted for that target,
the next refresh takes the new scene. Close revokes the window immediately.
The window thread keeps pumping until the renderer releases the surface
and acknowledges retirement, then destroys the HWND.

AppKit animates the original window over the fullscreen transition.
The main actor resolves logical bounds, backing
pixels, scale and display timing together. Equal geometry does nothing.
Outside AppKit-paced motion, geometry changes revoke the previous
attachment before the new configuration enters the render inbox.
Visibility, layer, range, scale, display and refresh changes always do so.
A visible layer on the same display keeps its link across ordinary resizes.
Changing refresh preference resets the timing sample. Hiding, changing
displays or replacing the layer invalidates the link.

A moving window shows each size in the transaction that moves it.
During a custom fullscreen animation, successive sizes on the same
display share one attachment generation, and the layer presents with
its transaction. The render thread invalidates the link and acquires a
drawable on a worker as soon as it learns a size, so an outstanding
wait never occupies the render thread. In the geometry callback the
main actor gives the scene its size, runs the UI turn, waits for the
frame and presents the drawable before returning to AppKit. The Metal
commit signals that drawable and leaves presenting it to the main
actor. The render thread answers every layout once, with a frame or
with none. A newer size abandons a layout whose drawable has not come.
The main actor waits at most 100 ms. A later frame, and the one a
movement opens with, present when they arrive. A frame that arrives
after the window rests is dropped, because the link draws from there.
Ending the transition revokes this generation and applies the latest size.
On success or failure, wait for any acquisition to return before
installing the link again. Ordinary occlusion suspension resumes after
the animation. Panels and Reduce Motion use the system transition.

During a live resize, each changed size uses the same geometry handoff.
A view display link watches for a refresh without motion in the tracking
loop. It never supplies drawables. A stationary hold or release gives
pacing back to Metal, so animation continues while the edge stays put.
Resuming the drag hands the next size to AppKit again.

An isolated programmatic size change keeps Metal pacing. If the visible
window changes size again before the output admits a submission, AppKit
drives subsequent sizes through the same handoff as a moving edge.
Compare submission serials on this output only. A stationary refresh,
detachment or change of visibility ends the evidence for continued motion.
This detects starvation without introducing a timeout or a second queue.

During a Spaces transition, keep the latest requested destination
separate from the confirmed mode. After AppKit confirms, dispatch a
pending reversal on the next main actor turn. Failure and close clear
the pending request. Immersive motion can reverse directly, and only
the current animation may confirm its destination.

Ordinary fullscreen uses a Space managed by AppKit. An explicit immersive
request instead borrows application presentation options for the key
window in its current Space. The same geometry handoff drives the
shadowless, borderless window to the full screen frame. Reduce Motion
applies that frame immediately. The host restores system controls on
exit, loss of focus, display reconfiguration or close. Only confirmed
state reaches presentation observers. Scene insets describe the safe
edges, extra usable rectangles and excluded regions in logical points.
Hit testing skips excluded points. Accessibility omits elements wholly
inside an exclusion while retaining visible children.

After a logical resize, the window waits for its own UI publication
before drawing or sampling retained animations into the new viewport.
Another window's publication cannot satisfy that request. The render
thread stays free to serve other windows. The delegate checks link
identity and texture dimensions and format. It consumes only the update's
drawable. The frame reserves a serial on the current attachment immediately
before the commands that present it are committed, so a window whose
attachment changed during recording refuses the frame. The
composition queue presents it right after the frame's own commands.

Each window allows two outstanding frames across attachment changes. A
completion returns its serial. The first failure in a row asks the
current attachment to draw its scene again. A revoked attachment's
late completion can neither consume nor renew that retry. Closing a
window never waits for a completion.

The [tick gate](../../platforms/apple/Sources/ApplePresentation/AppleOutput.swift)
keeps one unclaimed target and one scheduled delivery per window.
The UI runs its normal frame order and publishes immutable roots and scene
state. The Metal thread adopts every publication and samples retained
animation independently while the UI owes a response. The UI alone
advances animation lifecycle. Configuration and arm requests coalesce per
window. Admission limits are 128 windows through detach, 64 external
surfaces and 128 imported or queued frames through GPU release.

A scene revision spans windows. Its publisher identifies the UI reply
and owns its input observation. Every output still adopts the scene.
An idle peer can settle a continuous delta before waking its display
link. Its accepted plan must still match the target, source, topology,
explicit roots and lock generation. Changed, damaged, sampled and
animating layers must all fall outside the indexed appearances. Pending
copies, resource changes and outstanding work prevent this shortcut.
The same index scopes animation demand. Moving links or missing evidence
keep conservative behavior. A peer can still check damage alongside a
pending UI request. A required redraw survives the check.

Publication credit returns to the windows that failed to publish. The
Apple executor keeps one shared snapshot between batches. When several
snapshots occupy the store, draining the batch returns credit. Drop
the baseline only when it alone blocks publication and no releases
are pending.
Decode completions go to the render thread. It checks pending handles
and output image generations, since another frame may have drained a
completion already. A drained queue with current image generations wakes
no window. Known consumers check their retained scenes directly. A
missing scene or pending layout requires a UI turn. With only hidden
consumers one visible window can drain the queue. Unknown consumers
or memory pressure allow a general wake.

Each Linux client connection has one Swift actor running its reactor on a
dedicated thread. That thread connects, polls the display alongside its
request wake, dispatches native listeners, flushes and disconnects. It
checks actor and thread ownership at proxy access and callback entry. Each
prepared read ends in a read or cancellation. Write interest lasts only
while a flush is blocked. Registry binding and xdg-shell pong replies
continue while the UI actor is busy.

The application and shell register only a delivery eventfd with their
UI reactors. Generated requests carry logical identities. Native callbacks
copy borrowed data and adopt descriptors and child proxies before queueing
typed events. Policy delivery looks up the weak receiver on the UI actor. A
destroyed handle cannot receive a queued event or be confused with a
reused wire ID. A nested drain cannot deliver another callback.

Each direction admits 4096 messages, 4 MiB of variable payload and 128
transferred descriptors, including the snapshot being serviced. A whole
surface transaction can refuse admission at capacity. Exhaustion for an
ordered message that cannot be deferred fails the connection with
`ENOBUFS` and wakes both ends. The last handle
signals shutdown without joining the owner. The owner cancels its read
and disposes native proxies before disconnecting.

Startup awaits one sync after requesting the registry and another after
publishing bindings and queueing dependent requests. Both share a
five-second deadline. Cancellation, timeout and peer loss prevent renderer
creation. Dropping a sync stops observation independently of socket service.

The [render owner](../../platforms/linux/window-client/Sources/WindowClientRender/RenderOwner.swift)
creates and releases the Vulkan device, GBM pools and renderer on one
private thread. Generated render requests use the connection's ordered
queue. Callback, feedback and release routes send identities to the
renderer without entering UI dispatch. The render clock samples a target
at callback delivery. Both Linux hosts drain a finite input snapshot
before running the UI frame, including on a render-only wake. The shell chooses the
earliest target and breaks ties by output identity. The standalone host
uses each window's own target. Recording and feedback
accounting use the same target that the scene received.

UI publication carries immutable surface state, geometry, roots and a
leased scene. The render owner adopts revisions in order and keeps the
newest scene for eligible outputs. While UI delivery is pending, a tick
can sample retained animations on a private tree copy. Only the UI store
commits animation lifecycle events. Feedback, retirement and presentation
continue independently. The render inbox charges up to 4096 commands
including the active batch. The host admits 128 surfaces. Each keeps one
pending frame, one callback, up to eight feedback records and at most 256
input timestamps per frame. The UI receives a single scheduled drain with
the latest unclaimed target and commit report per surface. External images
reserve 64 separate releases, each with up to four plane descriptors and
one acquire fence. Shutdown closes admission, releases GPU resources
on the render thread and resumes the host asynchronously before exit.

A pointer, touch or hold event passes the seat's gate on the connection
thread before it is queued for the UI. While a scroll session holds a gesture,
its movement goes there and never enters the queue. The gate's lock is taken
before the session's, and neither is held across a call to the UI. The renderer
samples the session for each target.

A render endpoint admits a buffer's plane descriptors, creation and
synchronization timeline as one bounded setup batch. A failed allocation
publishes no partial setup. The buffer may then serve multiple frames.

The [surface transaction](../../bindings/wayland/Sources/WaylandClientDispatch/Support/SurfaceTransaction.swift)
binds one generation, clock attachment and configure decision. Receipt
of a configure on the connection thread replaces authority immediately,
even before UI delivery. A serial can wrap, so the decision also identifies
that particular event. The UI accepts a decision for its own role. A
buffer takes its permit before recording. The owner checks it again at
the start of the batch. A superseded batch emits nothing. Other surfaces
can continue submitting.

The first accepted commit answering a decision carries its acknowledgement
once, followed by pending state and the frame's requests through commit.
Setters replace pending values. Relative restacks keep their order.
Synchronized children commit their own content before the parent latches
it with the position and stacking requests. The owner consumes staged
state only when it applies the batch. Each of the pending state, decision
and frame packets is limited to 64 requests and 64 KiB of variable payload
with no transferred descriptors.

Reserve one submission result before admission, up to eight per surface
and 128 per connection. The result slot survives saturation of UI events.
Marshalling a commit, receiving a frame callback, presenting or discarding
feedback, and signalling a release point are separate outcomes. A clock
keeps one callback and up to eight feedback requests. Each buffer use
identifies the buffer and its timeline point. Superseded work waits only
for producer completion. Detaching a clock cancels its feedback observation
without granting buffer reuse.

Before a layout crosses to a presentation owner, the text backend records
its paint operations once into an immutable Skia picture. At recording,
glyph positions including line offsets use a 1/256 point grid. This keeps
an integer page translation from changing which subpixel mask Skia selects
at native 1× and 2× scales. The UI queries the original paragraph for
metrics and hit testing. Recorders borrow only the picture and layout width.
The registry lock protects table access and never spans replay or final
resource destruction.

Every frame Bitmeadow produces aims at a presentation the platform names, and
everything in the frame is sampled at that presentation's time.

- **One time base per platform.** Presentation times, animation begin
  times, input timestamps, and deadlines are nanoseconds on the platform's
  presentation clock: `CLOCK_MONOTONIC` on Linux and Android, and the host
  time base of `CACurrentMediaTime` on macOS. A host's "now" reads the same
  clock.
- **One clock per presented surface and per output.** Each surface a host
  presents has a `PresentationClock`; each output the compositor drives has
  its own clock on its `Display`. Work arms a clock, and its tick delivers a
  `FrameTarget` with a predicted presentation, a submission deadline only
  when supplied, and a cadence estimate when known. [Frame scheduling](#frame-opportunities)
  keeps elapsed animation time independent of the callback count. A clock with
  nothing armed delivers nothing, so a surface without work, or one the
  platform shows nowhere, renders nothing while its process keeps serving
  input and its connection.
- **The compositor arms its outputs from state.** Each turn of its loop,
  after composing what is due and before choosing how long to sleep, it arms
  every output's clock from what the state wants: the retained store
  animating or holding a revision an output has not presented, each queued
  content update's latch, and the waiting layout transactions' timeouts.
  Events arm nothing they leave waiting; one-shot requests (input, damage)
  are flags in the clocks. A frame that draws nothing new therefore never
  strands an animation. When all clocks are idle after arming and no
  Wayland SHM snapshot read is queued or active, have the renderer free
  [retired staging storage](../desktop/wayland/swift-wayland-architecture.md#returning-memory).
  A shortage of credit starts it at once, and nothing waits for it.
- **The platform supplies every target.** The display that drives an output
  keeps its [refresh timeline](../../desktop/compositor/Sources/CompositorDisplayPlanning/RefreshTimeline.swift):
  the last refresh the kernel dated and the mode's period. It sends the
  timeline with every completion, so the commits of the cursor plane, the
  fences the display waits for and the desktop's frames aim at the same
  refreshes. Every time is on `CLOCK_MONOTONIC`. A date predicts for a
  second, since network time adjusts that clock's rate. After that, work
  starts at once and its completion dates the timeline again. Nothing asks
  the kernel for a refresh in between. A prediction schedules work and never
  says when something showed.
- **One rule starts a frame.** The compositor latches client commits as far
  ahead of the refresh it aims at as the slowest of the last 64 frames took,
  plus a 1 ms commit margin. Count from the deadline to start the frame
  through readiness, the later of the offer and render completion. Add
  the part of the successful [display commit](../../desktop/compositor/Sources/CompositorRendererLinux/ScanoutExchange.swift)
  after readiness. Leave out any hold before that attempt for a previous
  flip, a client fence or an earliest presentation time. Measure readiness,
  acceptance and presentation separately. A frame asked for later than
  the deadline starts at once,
  and aims at the first refresh it makes if it takes as long as the last
  frame did, so one slow frame costs those after it no refresh they can
  make. Until a frame was measured the lead is half a refresh. The refresh
  that shows the last completed frame is taken, and the next frame aims at a
  later one. A replaced binding or a new mode drops the costs and the
  timeline, and the first frame after it leaves the costs alone, since it
  also pays for bringing the output up. See the
  [comparison of start rules](../graphics/native-render-qualification.md#one-start-rule).
- **A frame that shows nothing new keeps the output's pace.** An animation
  asks every output for frames, those it does not reach included. After a
  frame that changed nothing, its next one aims a refresh later, also where
  nothing predicts a refresh or a capture copies the output meanwhile. A
  frame wanted only for a capture presents nothing, so it composes at once,
  no sooner than a refresh after the last frame that presented nothing. New
  content preempts both.
- **Clients follow the output that shows them.** A Wayland surface ticks on
  `wl_surface.frame` and aims at the next available refresh on the grid
  its `wp_presentation` feedback reports. A fixed-rate client reserves one
  slot for an outstanding presentation when its callback arrives early.
  macOS requests the screen's maximum cadence and uses
  `targetPresentationTimestamp` for presentation and `targetTimestamp`
  for the submission deadline. Wayland supplies no latch deadline. Android
  uses the expected presentation and
  deadline of the preferred `Choreographer` timeline. One pending UI
  message carries the newest target for the active generation, including
  the same interval when known. Revocation clears an undelivered target.
  No host timer or assumed
  refresh interval stands in for any of them.
- **Animations are functions of presentation time.** A running animation's
  value depends only on its parameters, its begin time, and the target it is
  evaluated at, so each surface and each output evaluates it at its own
  target. An animation begins at the target of the frame that commits it.
  The compositor's window motion is layer animation in the retained store.
- **A frame has one order.** A scene's frame runs input that arrived since
  its last frame, with pointer motion coalesced; frame callbacks; main-actor
  animations; layout; then one publication stamped with the frame's target.
  The scene then asks for another frame if an animation or a frame request
  remains, including one that layout started. A request that pauses while its
  view is invisible asks for none until the view shows again.
  Input-to-presentation latency is measured from each event's timestamp to
  the presentation feedback of the frame that shows it.
- **A property can follow others.** A link gives a layer's position, size,
  opacity, corner radius, scroll offset, material opacity or a transform on
  top of its own the value of a bounded expression over what other layers
  present: arithmetic, minimum, maximum and piecewise linear mapping. The
  expression has no state and reads no clock. A link lasts until it is
  replaced, removed or its layer goes. It covers the layer's model and
  animations and changes neither, and yields to them when a layer it follows
  is gone. The store orders links so that each comes after those it follows,
  and refuses a whole transaction that brings a cycle or an expression out of
  bounds. Each display evaluates links after its animations, only those that
  a changed layer reaches. A scroll indicator's thumb follows its content this
  way. Whoever links a view gives it the same value, because hit testing and
  semantics read the view.
- **A loop follows repeating time.** A link can take the phase of a cycle as
  an input, so an indefinite motion has no beginning, end or completion. The
  phase counts from the origin of the presentation clock: loops of one period
  keep step, and rebuilding a view does not restart its loop. A delay staggers
  followers, and a mapping that rises and falls reverses. A loop asks for
  frames only while something it drives could show, meaning the container of a
  driven layer is attached, not transparent and not clipped away. Whatever brings it back
  into view is a change of its own. Frames that never stop hold back no other
  animation's completion: a revision settles once every output has shown it,
  whatever they have on the way since.
- **A window's motion is one animated value: its frame.** Layout changes
  are transactions applied at an output's latch once every client they
  resize has drawn, and the scene author springs the window's root frame
  once per model event. Every other layer follows the root's presented
  bounds through its `LayerResizing`, resolved by the renderer at each
  frame: the content viewport and titlebar autoresize inside the chrome
  insets, and the client's surface tree and the resize snapshot scale to
  fill the viewport from the full logical surface extent, including any
  client decoration margins. Buffer pixels describe the texture source: the
  part of the buffer a viewport shows, in the buffer's own pixels, and how
  the client turned it. Drawing a surface, a snapshot of it or a cursor
  undoes the turn, and a turned or cropped buffer is composed rather than
  given to a display plane.
  When decorations change, the new frame starts around the old content
  rectangle so the first frame keeps its size and position.
- **Interactive Wayland frames can present as soon as ready.** The native
  client samples animation at the expected presentation time and keeps that
  estimate for feedback. Only an explicit `wp_commit_timer_v1` request
  constrains when a Wayland update can show. On Android, where
  the Vulkan device and surface offer `VK_EXT_present_timing`, the present
  carries its target and the driver holds the frame until then.

#### Frame opportunities

A request expresses demand. A tick offers work toward a target.
Submission, GPU completion, display and release are distinct events. The
host owns the clock and the final drawable, and a view inside a composed
window shares its window's opportunity. A host's target and a producer's
simulation step can differ. Leave a deadline absent when the platform
supplies none, and never derive one by subtracting an interval.

| Apple reference | Adopt | Boundary |
| --- | --- | --- |
| [CAMetalDisplayLink](https://developer.apple.com/documentation/quartzcore/cametaldisplaylink) | Use the update drawable and evaluate animations at the upcoming target. | A callback cannot prove display. |
| [CAFrameRateRange](https://developer.apple.com/documentation/quartzcore/cadisplaylink/preferredframeraterange) | Negotiate preferences with the system. | Display modes, power and workload can change the delivered rate. |
| [CAMetalDisplayLink.Update](https://developer.apple.com/documentation/quartzcore/cametaldisplaylink/update) | Distinguish a drawable, a rendering deadline and predicted display time. | Other hosts may supply only a time or no drawable. |
| [Preferred latency](https://developer.apple.com/documentation/quartzcore/cametaldisplaylink/preferredframelatency) | Treat latency as a scheduling decision. | Buffer capacity bounds ownership independently. |
| [CAMetalLayer](https://developer.apple.com/documentation/quartzcore/cametallayer) | Keep acquisition and presentation with the surface owner. | An external image producer owns its intermediate textures. |
| [MTKView](https://developer.apple.com/documentation/metalkit/mtkview) | Support continuous, invalidated and explicit drawing. | Require a second consumer before creating a public GPU view. |

Add a public cadence preference only for a concrete smoothness and power
tradeoff. [Cadence across displays](../desktop/compositor/compositor-hardware-qualification.md#cadence-across-displays)
holds the checks.

#### Application frame handoffs

The UI actor owns views, model mutation, window policy, input delivery,
layout and scene publication. The render executor owns target selection,
the adopted scene, recording, device submission and GPU retirement. On
Linux the connection reactor alone owns the display, proxies, callbacks,
wire order and display descriptor. No owner waits synchronously for
another. Native handles stay on their owner through destruction.

Apply the [handoff rules](#owners-and-handoffs)
to each route. Before enabling a route, declare its finite item, byte
and descriptor limits, including work in flight. Size completion storage
from the maximum admitted uses. Reserve the result before accepting the
work. Publish typed messages before waking and recheck after draining.
Keep close and revocation observable even when data capacity is exhausted.
Exhausting UI delivery capacity cannot stop retirement of accepted uses.

| Route | Ordering and admission |
| --- | --- |
| Linux connection to UI | Preserve input transitions, serials, configure and lifecycle order. Coalesce motion only between compatible transitions. At capacity defer dependent submissions. If an ordered event cannot be retained or deferred, fail the connection explicitly. |
| UI to Linux connection | Address policy decisions to the surface generation and applicable configure serial. Reject stale decisions. A configure requiring UI work holds submission for that surface alone. |
| Platform clock to render executor | One outstanding tick request per armed surface. Match a tick to its attachment. Keep presentation feedback and release records independently of tick demand. |
| Render executor to UI | Reserve one outstanding frame request per surface. Send the selected target and the input sequence through which to drain. While occupied, keep demand armed without scheduling another UI job. |
| UI to render executor | Keep one newest unclaimed immutable revision per scene. Transfer accumulated damage and outstanding obligations before retiring a superseded revision. |
| Render executor to Linux connection | Reserve a buffer use and its outcomes before queuing a complete commit. Reject an obsolete generation or configure before changing pending surface state. |
| Presentation adapter to render executor | Match feedback, release and failure to the original submission and use. A frame callback, presentation feedback and permission to reuse a buffer are distinct events. |

For a tick requiring UI work, establish the input sequence on the input
owner before delivering the frame request. Run the [frame order](#presentation-clocks)
once with that target. Acknowledge the request even when it produces no
publication. Rendering can use the last eligible revision while UI work
is pending. New demand selects a fresh platform target.

On Linux emit the applicable configure acknowledgement and pending state
with the corresponding commit in protocol order. Reentrant callbacks may
enqueue later work. They cannot interleave a second transaction or invoke
UI code inline. The connection owner finishes or cancels each prepared
read before removing its registration.

On detach, revoke admission and disarm the old clock. Cancel unsubmitted
work and retire accepted uses through their original owners. Late events
may settle old obligations and cannot affect a replacement with the same
numeric ID. Return producer release only after the last reader. Destroy
native resources on their owners before ending their executors. Report
shutdown completion asynchronously once every reserved outcome is settled.

#### Compositor presentation

The compositor's contracts to clients:

- A commit is one content update: its buffer and surface state, role state,
  subsurface stack, and its synchronized children's cached updates, applied
  whole and in commit order.
- The commit settles what it shows. A buffer the client destroys afterwards
  keeps its contents, however long the update waits to apply, as it does
  when a client recreates its swapchain. A buffer destroyed before its commit
  shows nothing, like a null attach.
- The commit that answers a layout transaction (a toplevel's acknowledging
  the configure the transaction sent, or an Xwayland window's buffer at the
  size the compositor asked of its X client) applies at the latch that
  applies the transaction, in the same scene publication as the frame change.
  The client's content for a new size never shows in the old frame.
- An update applies only once the buffers it attaches have finished
  rendering: its `wp_linux_drm_syncobj_v1` acquire point has signaled, or,
  without one, the writes in its DMA-BUF's implicit reservation have. The
  loop wakes on the point's eventfd or the exported sync_file, so a frame
  never latches a buffer its GPU work would have to wait for, and the
  surface keeps showing its previous content meanwhile. The loop sleeps on
  that descriptor until content servicing or a latch has seen the buffer
  ready, and nothing else asks: a buffer that turns ready at any moment
  before the loop sleeps wakes it, and the update applies on that turn.
- A `wp_fifo_v1` barrier holds the next update through the latching
  deadline of an output showing the surface, or for a second while no
  output shows it. A deadline gives no evidence of sampling or display.
  A `wp_commit_timer_v1` timestamp holds its
  update until the first frame aimed at or after it. A replacement buffer
  takes its own bound. Each output freezes bounds with the scene and DRM
  takes the latest one among the content generations actually sampled.
  Without a recent fixed-primary observation the display thread waits
  until the timestamp itself. Otherwise it excludes every refresh that
  might precede the bound, including clock uncertainty and drift.
  The wait stays cancellable until submission. For a ready, uncovered
  composition on the [qualified NVIDIA pair](../desktop/compositor/compositor-hardware-qualification.md#clock-and-boot-verification),
  the driver can enforce the last exclusion in GPU raster time. A refused
  threshold leaves the same offer waiting for software release.
  While that primary is pending, only a position change of the retained
  cursor can pass it. The move has no event and cannot complete a frame or
  establish visibility. A refused move remains due unless superseded.
  An unconstrained, ready commit made before an output's repaint deadline
  can appear at that output's next presentation.
- A frame callback requests a repaint opportunity on one
  [pacing output](../../desktop/compositor/Sources/CompositorWaylandRuntime/SurfacePacing.swift).
  An accepted submission on that clock completes the callbacks of the
  trees it shows so clients can draw while the flip is pending. A later
  discard cannot replay the opportunity. On an unchanged
  output a shared deadline services the latched callbacks at the target,
  at most once per refresh. Submission wins a race with that deadline.
  Hidden trees hold callbacks. Callbacks supply no display,
  buffer release, lock or capture evidence.
- Presentation feedback belongs to the commit shown. A frame can reuse
  a composed image without another client read. Only sampled resources
  with pending acquires supply GPU waits and fence diagnostics. A direct
  contribution qualifies for zero-copy feedback. A DRM flip qualifies
  for Wayland hardware completion. Advertise a hardware clock only
  when the backend establishes that hardware measured the timestamp.
  Order recordings and control observations by accepted flip within
  the binding, including cursor commits. Carry the extended CRTC
  retrace count separately. A refresh can pass without a commit and
  a cursor can complete between refreshes. Send zero in both Wayland
  sequence words when the count is unknown. A virtual output that
  counts only submitted flips has no retrace count either.
  The [physical resize trace](../graphics/native-render-qualification.md#nvidia-display-baseline)
  shows why event delivery alone cannot establish refresh phase.
  Match the binding and pending commit before interpreting the timestamp.
  A missing, unconvertible or too early time, or one further ahead than the
  blanking before a refresh, still completes that
  submission and dates nothing. An independently matched image can still
  supply the presentation time. When presentation timing
  is unavailable, use monotonic receipt as the estimate and report zero
  refresh and retrace count, never the refresh the timeline predicts, which
  may lie ahead. Keep readiness and release evidence. An
  invalid counter alone leaves a valid event time usable.
  Superseded content no frame showed receives a discard.
- The kernel dates a completion with the refresh that shows the commit. The
  admitted NVIDIA driver completes a commit as soon as it took it, and dates
  it with the refresh [before the one that shows it](../graphics/native-render-qualification.md#what-the-kernel-dates).
  At fixed refresh that date moves the timeline, and the frame takes the
  refresh after it. At variable refresh it tells nothing. The driver's image
  observation tells applications when their frame appeared, and holds back a
  frame that asked for a time. It schedules nothing else.
- Record readiness against the issued target at completion. Count a
  missed refresh only when a matching presentation trails a fixed target
  by more than half a period on the same grid. A later date cannot
  qualify a target nothing predicted. Changing mode, switching refresh policy,
  suspending or replacing the binding invalidates outstanding comparisons.
  Late evidence can settle its own target without rewriting the timing
  of the latest completion.

[Callback visibility](../../desktop/compositor/Sources/CompositorWaylandRuntime/SceneFeeder.swift)
uses scene visibility, window overlap, lock state and fullscreen
occlusion. [Submission](../../desktop/compositor/Sources/CompositorWaylandRuntime/WlCompositor.swift)
includes the shown roots' descendants for callbacks. It freezes each
commit and attachment with its [views](../../frameworks/rendering/Sources/RenderModel/Planning/FrameSampling.swift)
on the accepted path. The source and destination describe each mapping.
Visible regions exclude proven opaque coverage in output pixels.
Backdrop inputs can survive even with no directly visible pixels.
Repeated views share the commit's feedback and release authority.

Choose the largest union of visible views in logical square pixels at
one latch. Retain the previous eligible output while its area reaches
two thirds of the largest. Break initial ties by faster refresh then
lower output ID. A shown descendant without measured coverage keeps
its tree's eligible clock or uses the lowest visible ID. At 60 and
144 Hz this [comparison](../graphics/render-benchmarking.md#display-work)
keeps a sliver on the faster display from taking over and avoids
switching back and forth near equal coverage. Scale preference, color,
damage and retirement remain independent.

The [feedback implementation](../../desktop/compositor/Sources/CompositorWaylandRuntime/SurfacePresentationState.swift)
reports the chosen submission's timing and every client binding of
that output as soon as its flip arrives. A superseded commit seen only
on another display uses that display's flip. Output generation and
submission identify the proof. Hardware flags require a hardware flip.
Under VRR [protocol](../../bindings/wayland/Protocols/wayland-protocols/stable/presentation-time/presentation-time.xml)
version 1 gets zero refresh and newer versions get the fastest known
interval. Only version 3 gets rate flags. Consecutive client-driven
direct updates with different attachments on the same binding prove
variable cadence. A competing redraw breaks that evidence.

The Wayland client predicts fixed slots from fixed-rate feedback. A
variable-rate interval bounds the earliest next presentation. Version 3
feedback with neither rate flag leaves cadence unknown. Version 1 or 2
clients use a nonzero interval as a grid estimate. Version 2 cannot
distinguish a nominal VRR interval from a fixed one. Count a missed slot
only for an unchanged predicted grid when presentation trails the target
by more than half a period. Ignore older feedback for grid updates.

### Window frame observations

The [window probe](../../frameworks/presentation/Sources/BitmeadowPresentation/WindowFrameProbe.swift)
travels with a publication. The render owner associates it with one
window, attachment generation and submission. Record submission return,
observed GPU retirement and drawable or Wayland feedback independently.
A surface callback starts at receipt on the connection thread. A Metal
frame starts on the display link that records its drawable. A still Linux
publication leaves its tick to the UI. macOS reports no time for the
drawables that follow a rest, though the display scans them out. Record
those as untimed, never as discarded, and draw nothing again for them.
See [resuming after idle](../frameworks/ui/native-layout-qualification.md#resuming-after-idle).
The [history](../../frameworks/presentation/Sources/BitmeadowPresentation/WindowFrameHistory.swift)
bounds the recording, preserves uncertainty and requires explicit
contributors to resolve input. Only a target named by the host can
measure variable-rate presentation error. Advancing an expired target
creates a prediction and clears that attribution. See the
[window timing checks](../graphics/application-render-qualification.md#window-frame-timing).

### GPU clocks

The driver controls GPU frequency. The compositor submits useful work
and communicates deadlines through fences. It never requests a clock
floor, generates work to keep clocks high or schedules a wakeup for
power management.

A commit's readiness asks its buffer's fence to signal by the earliest
next latch of the outputs its surface is on, or the primary output's.
Use `SYNC_IOC_SET_DEADLINE` on the sync_file exported by a DMA-BUF or
a zero-timeout `DRM_SYNCOBJ_WAIT_FLAGS_WAIT_DEADLINE` wait on its syncobj
acquire point. The kernel's atomic helpers give a plane's in-fence the
vblank it aims at. Drivers may ignore these hints. Measure the
[first response after idle](../graphics/render-benchmarking.md#physical-window-transition-control)
separately from sustained work and return to idle.

## Session and configuration

`nucomp session` owns XDG roots, the private runtime directory, private session bus, standard environment coordinates, and immutable launch configuration. The compositor owns the Wayland socket and display state. The shell receives no privileged Wayland identity.

The configuration service, which the session process hosts, is the only reader/writer of the user desktop JSON document. It validates `BitmeadowConfiguration` and publishes typed render-server and shell projections with epoch/generation identity. Invalid reloads preserve the last valid generation.

The session process also serves the control socket that `nucomp msg` connects to, at `control.sock` in the session's runtime directory. It accepts only the user's own user ID, answers configuration requests from the hosted configuration, and forwards the compositor's requests (outputs, bindings, actions, windows, frames, and captures) over its channel to the current compositor as the same `ControlRequest` values, keyed by request ID. A `watch` keeps its connection and streams the compositor's events, each tagged with the presentation that shows it. Neither the session nor the compositor ever blocks on a reader: a watcher that falls behind is ended with `watchOverflow`, and a replaced compositor ends every stream with `ownerRestarted`. A capture's pixels travel as a sealed memfd. Replacing the configuration requires the elevated capability the session grants the shell, presented as a descriptor and compared by identity. It starts applications itself: a `launch` request, which the shell sends for every launch and `nucomp msg launch` exposes, runs the application as the unit `app-bitmeadow-<name>@<random>.service` of the user's systemd manager in `app-graphical.slice`, part of the unit that contains the session, so an application outlives a shell relaunch and ends with the session.

## Product identity

Each deployable name has one definition, and every producer and consumer reads
it there: product and display names, executable and library basenames,
systemd units, the reverse-DNS identifier, the environment-variable prefix,
package names, and owned filesystem leaves. Call sites ask for a semantic
location -- the configuration file, runtime installation metadata or a
cache root -- and never append `bitmeadow`, `.bitmeadow`,
`share/bitmeadow`, or a basename themselves. Swift consumers share one
`package`-visible definition; the Android Gradle and JNI build reads one
constants file generated from it. Centralization does not mean
configurability: the definition is not a rebranding switch.

| Class | Treatment |
|---|---|
| Supported Swift API (`Bitmeadow`, `BitmeadowDesktop`, `BitmeadowGPU`, `BitmeadowGPUView`, `BitmeadowFoundation`, `BitmeadowSessionProtocol`) | Branded; it is the namespace clients discover. Declarations inside do not repeat `Bitmeadow` without a real ambiguity. |
| Automatic layout | BitmeadowUI owns the solver, arranged views and public layout values. Applications use `import Bitmeadow`. |
| Other source or binary contracts (`BitmeadowConfig`, `cloud.bitmeadow.android`, `libbitmeadow-android.so`) | Renamed only through an explicit API or ABI migration. |
| User-facing and installed identity (the `nucomp` command, `BitmeadowCompositor`, `BitmeadowShell`, systemd units, `share/bitmeadow`) | Branded, read from the one definition. |
| Developer tools (`collider` and its packages) | Their own product contract. |
| Internal implementation | Domain names (`SessionSupervisor`, `SupervisedChild`), never a product prefix to show ownership. |
| Specification and upstream names (XDG, D-Bus, Wayland, Vulkan) | Preserved exactly. |

Use the domain name for private imports, generated targets, tests and
dedicated source directories. Keep the installed executable basenames
including `BitmeadowShellPamHelper`. Keep `BitmeadowSynchronization` distinct
from Swift's `Synchronization`, both reachable from the UI framework. `ControlProtocol`
is a package module. Its wire contract is independent of the module name.

Protocol-local names stay neutral where their boundary already disambiguates
them: `control.sock`, `wayland-0`, `environment.sh`. A rename migrates
persisted user state once or resets it; caches and checkout-local state reset,
runtime state never migrates, and no aliases or dual reads are added.

## Toolchains and artifacts

macOS builds with the Xcode `collider/roles.json` declares, which a host
installs and Collider runs by path under its
[macOS confinement](../collider/collider-architecture.md#macos-confinement):
every Mac that holds that Xcode writes the same bytes, whatever else it
installs or selects. The Mac runs no containers. Linux x86_64 builds natively with swift.org's pinned toolchain
in roots of Collider's [Linux environment](../collider/collider-architecture.md#linux-environment):
pinned trees of the toolchain and of Ubuntu 26.04's packages, which every
Linux x86_64 host assembles to the same bytes whatever it installs. A pin
changes by the [update procedure](../collider/collider-build-qualification.md#linux-environment-updates),
reviewed as a dependency update. Android
builds in the same Linux x86_64 role with the official Android Swift SDK; CI
runs both on GitHub-hosted runners as the [CI architecture](../collider/ci-architecture.md) describes.
Bitmeadow never builds a Swift compiler, Swift driver, LLVM, Clang, a Swift
runtime, or Linux host tools, and there is no builder image or target Swift
SDK.

Native dependencies such as Skia, Wayland, and Tracy's receivers are Collider
products: each builds once per key and every machine fetches it.

`third-party/skia` is a commit on the `bitmeadow` branch of the
[Skia fork](https://github.com/bitmeadowhq/skia), which carries the
[fix](../graphics/graphite-composition-audit.md#where-producer-ordering-can-fail)
that Metal needs on top of Skia's newest `chrome/mNNN` milestone branch, and
tracks Skia's milestones on its own. CEF is an unmodified upstream release,
the official minimal distribution `cef-builds.spotifycdn.com` publishes for a
stable release on CEF's newest release branch: `bindings/cef/distribution.json` pins
its CEF and Chromium commits and each target's SHA-256, Collider acquires it
on the host and packages it, and Bitmeadow builds no Chromium. A need upstream
does not meet is met through configuration or in Bitmeadow's own code, never by
changing Chromium or CEF. The Skia fork changes only what is broken upstream.
[Collider's architecture](../collider/collider-architecture.md) owns keys, the product
store, local storage, and execution; underlying build systems keep their own
incremental state, and Collider validates source submodules but never mutates
them.

### C++ standard library

Every platform builds Bitmeadow with its stock Swift toolchain and that
toolchain's own C++ standard library: libc++ on Apple platforms and Android,
the MSVC STL on Windows, and libstdc++ on Linux. Bitmeadow compiles no Swift
runtime of its own; Linux uses the official swift.org runtime. Swift's C++
interoperability is built against each platform's own standard library, and a
prebuilt C++ library links only into a build that uses the same one, so a
third-party application builds against the published Bitmeadow SDK with
`swift build` and any stock Swift 6.4 toolchain, exactly as on macOS.

Nothing validates which C++ standard library a binary links: each platform's
toolchain selects its own, and the runtime ELF ownership check fails on any
library no contract owns. On Linux, `libstdc++.so.6` and `libgcc_s.so.1` are
host-owned. The libstdc++ floor is Ubuntu 26.04's link-time library, that of
its default compiler GCC 15, not its newest runtime: Ubuntu ships each GCC's
own `libstdc++.so` in `gcc/<triple>/<version>`, so a stock `swift build` links
only the symbols GCC 15 defines even though the installed `libstdc++.so.6` is
GCC 16's. Every prebuilt C++ library the SDK ships compiles against GCC 15's
headers.

Chromium and CEF are the exception inside their own boundary: CEF links its
private libc++ and exposes only a C ABI.

#### Locks

Bitmeadow guards shared state with `BitmeadowSynchronization.Lock`, never
`Synchronization.Mutex`. On Linux, `Mutex` acquires a contended lock in the
standard library's uninstrumented slow path (`_lockSlow` is not emitted into
client code), so ThreadSanitizer cannot see the acquire and reports every
contended section as a race. `Lock` is `pthread_mutex_t` on Linux and Android
and `os_unfair_lock` on Apple platforms, both of which the sanitizer
intercepts, so a race it reports under a `Lock` is real. Its `withLock` has
`Mutex`'s shape. `Atomic` and the rest of `Synchronization` remain in use.

Collider's portable WASI comparisons check for unshared wasm32 memory
before execution. In that configuration the lock rejects recursive access
before projecting the value. `withLockIfAvailable` returns nil on a busy owner.
Both forms restore access on normal return and throw.
The [Web SDK](../platforms/web/web-platform-qualification.md#threaded-sdk-delivery)
requires the ABI exercised by the [threaded probes](../../collider/internal/webthreads/probe.go).
Declare `BITMEADOW_WASM_PTHREADS` together with the pthread runtime,
atomics and shared memory. That ABI uses pthread mutexes. The presence
of Swift's Synchronization module alone does not imply pthread support.
Keep contended work on workers. The document can try a lock or consume
a release notification after the worker unlocks. Never wait for a worker
in a document callback.

`BitmeadowLogging.install` selects a synchronous receiver for bounded
UTF-8 lines. The registry snapshots the receiver before delivery and
releases displaced captures outside the lock. Replacing or cancelling a
registration lets an existing delivery finish. Cancellation only removes
the matching registration. The [native adapter](../../frameworks/foundation/Sources/BitmeadowDiagnostics/DescriptorLogging.swift)
serializes fallback writes and descriptor replacement. The lender can
close the previous descriptor after redirect or reset returns. Browser
Wasm drops records when no receiver is installed.

### Linux ABI contract

Bitmeadow produces one Linux runtime artifact, for x86_64, and that same
artifact runs unchanged on every supported distribution. Distribution packages
install that artifact and satisfy its host integration requirements; they never
select a different build, patch Bitmeadow, or add a distribution-specific runtime
path. Linux arm64 is not a supported target.

The supported Linux platform requires x86_64; glibc 2.43 or newer, the ABI of
Ubuntu 26.04 LTS; DRM/KMS, GBM, udev, and libinput; a Vulkan loader and a
driver satisfying Bitmeadow's required Vulkan features; Wayland and Xwayland;
libseat with seatd or logind; D-Bus; PAM; and systemd user services. A
program that runs JavaScript also requires the distribution's ICU, version
74 or newer: Hermes's `Intl` opens `libicuuc` and `libicui18n` when a runtime
starts and stops with an error naming ICU where neither is found. No ELF
dependency records that library, so the host requirements name it. The
processor meets the x86-64-v3 level, which adds AVX2, BMI2 and FMA: Intel's
Core processors since Haswell and AMD's since Excavator. Every Linux image
[declares the level](../collider/collider-architecture.md#linux-processor),
so the loader refuses one on a lesser processor and names the reason. Systemd is
part of the platform contract; a non-systemd distribution needs a concrete
product requirement and a direct replacement of the systemd-dependent session
and D-Bus transport boundary, not an alternate code path. Ubuntu 26.04 LTS is
the baseline and the release checked on real hardware; Fedora and Arch are
checked in hosted CI `container:` jobs. Ubuntu 24.04 and earlier, Debian 13, and RHEL 10 are below the baseline and
unsupported.

Collider classifies every runtime ELF dependency by SONAME into exactly two
groups, never by filesystem location:

1. **Artifact-owned** libraries ship in the runtime: the official Swift runtime
   and native libraries Bitmeadow builds.
2. **Host-owned** libraries stay external because they are the operating
   system, hardware stack, or security policy: glibc and its loader, libstdc++
   and libgcc, Vulkan drivers, DRM and GBM, udev, libinput, libseat providers,
   PAM modules, OpenSSL 3 (`libssl.so.3`, `libcrypto.so.3`), and the other
   explicitly named platform libraries.

An unclassified dependency, a basename collision, an absolute dependency path,
an unresolved relocation, or a glibc import newer than `GLIBC_2.43` fails
staging and validation. Staging copies the whole artifact-owned transitive
closure, leaves host-owned libraries external, and gives every executable and
library origin-relative runpaths; the staged tree embeds no build, sandbox, or
distribution path. The runtime ELF report records the minimum glibc ABI and the
owner of every direct dependency, and the installed host requirements derive
from the same source as staging.

The runtime layout is the relocatable generation-based tree. Host integration
is a separate payload beside it: immutable Wayland-session and PAM templates, and machine-readable
host requirements. PAM authentication requires the dedicated `bitmeadow`
service with no fallback to `login`. Distribution adapters (Debian/Ubuntu,
RPM-family, Arch-family) render those templates and declare only runtime
capability packages; they contain no source-build logic. Native package
production and repositories are owned by the
[Linux package distribution and update plan](../distribution/linux-package-distribution-and-update-plan.md).

#### glibc baseline and dependency closure

Linux builds natively on the hosted `ubuntu-26.04` runner and on the
developer's Linux machine, in roots of the Linux environment's trees, and
links against the Ubuntu 26.04 packages the native tree pins. There is no
builder image, target Swift SDK, or separate sysroot: what a product may
link against is the native tree's package set, and what it may import is
the declared ABI baseline, a separate statement
that `validateGlibcImports` enforces. The baseline follows the link release's
glibc, 2.43, because the official Swift runtime itself binds symbols glibc 2.43
re-versioned (thirteen libm functions among them); holding a lower ceiling
would require forcing old symbol versions at link time, which Bitmeadow does not
do.

The link environment is closed under dependency in two graphs. The pkg-config
graph: every `.pc` file a declared package's `Requires`/`Requires.private`
names is present, because pkg-config fails a query whose `Requires` closure is incomplete,
and SwiftPM, building the SDK's Linux slice, treats a missing one as a warning
and silently drops its flags (PAM's `pam.pc` requires `audit`, which requires
`libcap-ng`). The ELF graph: assembly walks the whole dynamic closure,
including host-owned libraries whose exports satisfy the artifacts, and every
undefined symbol must be defined within it, so the declared package set is
that transitive closure. A library loaded by name at runtime (for example the
GBM backend `dri_gbm.so`) is not part of the graph. Every toolchain path (Meson
cross/native files included) derives from one constant; no checked-in file
restates it.

## Session testing

The desktop is tested as it ships. A session test starts `nucomp session`
with the executables the runtime assembles, drives a kernel KMS device and
libinput devices through the kernel, and observes the session only through
interfaces the product serves anyway: the control socket, Wayland capture,
presentation feedback, and system traces. Every session test is a Swift test
in a Collider lane, under the sandbox and keys every test runs under. There is
no test-only build, protocol, or hook inside the compositor.

| Tier | Runs | Proves |
|---|---|---|
| Fixture | The desktop in-process over the virtual output backend, in virtual time | Protocol, scene, transaction, and motion behavior, deterministically |
| KMS | `nucomp session` on vkms connectors, rendering on the GPU, with uinput devices on a test seat | The executables, supervision, DRM atomic commits and the order of their flips, the copy into a display without a GPU, libinput, and the pixels the display controller scans out |
| Seat | `nucomp session` on the machine's own connectors and `seat0`, from a VT | Real scanout and planes, VRR, HDR links, hotplug, VT switching, and every measurement: latency, GPU work and pacing at the display's own resolution and refresh |

[CI architecture](../collider/ci-architecture.md#session-testing) says which tier a test
belongs in and where each runs.

### Devices and seats

The GPU that drives a display renders for it. Rendering on one GPU for a
display another GPU drives is not supported: the compositor refuses the
pair before it takes the seat, naming the GPU that drives the display. A
display device with no GPU of its own, such as vkms or a USB dock, takes
copies from one GPU. One session drives every display of its seat, and a
composed frame never crosses from one GPU to another: client content
crosses only as a buffer both GPUs read, or as the one image carried
when a window moves. A window shown on two GPUs costs both. A GPU that
shows no display holds no compositor state, so it can suspend.

| Placement | Session |
| --- | --- |
| The integrated GPU drives the panel and every port | One GPU renders everything. |
| Panel on the integrated GPU, HDMI on the discrete GPU | Each GPU renders its own displays. The discrete GPU suspends while its port is empty. |
| A switch moves the panel between GPUs | The panel leaves one GPU and arrives on the other, as a moved cable does. |
| An external GPU with its own monitor | It renders that monitor and leaves with its cable. |
| A DisplayLink dock beside the panel | The dock copies frames from the boot GPU, or from the GPU named with `--render-device`. |
| A GPU named to render for another GPU's display | Refused at startup. |

Before taking the seat, a session [selects devices](../../desktop/compositor/Sources/CompositorRendererLinux/drm/DisplayTopology.swift)
from the DRM inventory and udev assignments without opening primary
nodes. It selects every display device on `--seat` (default `seat0`)
unless one or more `--display-device` arguments limit the selection.
`--render-device` names the GPU that copies for devices without a GPU of
their own. A session with none of those refuses it.

Only after libseat enables the session does the compositor
[probe the selected connectors](../../desktop/compositor/Sources/CompositorRendererLinux/drm/DisplayTopologyDiscovery.swift).
An earlier probe can [block the console flip during VT activation](../desktop/compositor/compositor-hardware-qualification.md#timeout-entering-a-test-session-on-2027-01-01-utc).
When a copying GPU is needed and none was named, prefer GPUs with a
connected display, then the boot GPU, then PCI order.
The session's primary GPU is that of the first named display
device, or else of the first GPU's own with a connected display, the boot
GPU's first. The session renders on it and on every GPU that renders for
a connected display. Each such GPU has a render owner of its own, a thread
named `render` on the primary GPU and `render<N>` on the
others, with its own device, Graphite context and imports. It drives
every display device it renders for, its own and those that copy from it.
A GPU none of whose displays shows, because none is connected or the
desktop turned them off, stays idle.

The primary GPU's render owner stays for the session. Any other GPU's
joins when a display device it renders for opens, and leaves when the last
of them closes, taking its imports, caches and device with it so the GPU
can suspend. Render owners have places that follow the order they joined
in and are never reused; the server keeps each one's device facts by its
place, and feedback names a GPU only while its render owner runs. A GPU
whose render node udev removes, or whose device is lost beyond the
replacements [renderer loss](#cursor-topology-and-publication)
allows, is gone: the desktop
asks its render owner nothing more, every display device it renders for
goes with its outputs, and the render owner ends once they closed without
waiting for the GPU. A request that owed an answer from it is answered by
another GPU or refused. Losing the primary GPU ends the compositor, and
the session starts it again.

Every scene publication goes to each render owner, and a render owner
holds a client surface's content only while its own outputs draw it. It
imports a DMA-BUF in a layout it samples and uploads SHM content from
staging in the primary GPU's memory, which every GPU imports. A client
buffer goes back to its client once, after the last render owner lets go
of it. A new buffer must take a layout some GPU samples, and one no GPU
samples is refused at once. A render owner that joins holds nothing any
client committed before: the desktop replays it each surface's newest SHM
image, and a surface's newest DMA-BUF reaches it as a carried image once
the surface shows on its outputs.

A surface's [DMA-BUF feedback](../../desktop/compositor/Sources/CompositorWaylandRuntime/Dmabuf.swift)
names as main device the GPU of the output that shows most of it. A
surface on outputs of several GPUs first gets, after any scanout tranche,
the main GPU's layouts every other GPU also samples. The default feedback
names the primary output's GPU, so a new client renders there. Feedback
is resent only when it changes, and a window in motion keeps the GPUs it
had, so crossing another GPU's output costs its client no pool. A GPU
whose outputs show a surface but hold nothing of its newest buffer,
because it does not sample the buffer or joined after its commit, and no
image carried to it earlier gets a
[carried image](../../desktop/compositor/Sources/CompositorWaylandRuntime/SurfaceCarriage.swift):
a GPU that heard of the buffer and samples it copies its image once into
linear host memory every GPU imports, after the client's acquire fence,
and the GPU shows it until the client commits a buffer it samples. A surface that
reaches another GPU's outputs carries one image, though its client never
commits again, and an image that arrives after newer content is dropped.
A client that keeps drawing in a layout a GPU showing it does not sample
leaves that GPU on the carried image, and the compositor logs that it
ignores feedback. Bitmeadow's [client stack](../../platforms/linux/window-client/Sources/WindowClientRender/WaylandBufferPresenter.swift)
renders on the GPU its default feedback names. For a surface whose
feedback names only another GPU, it copies each frame into linear memory
it exports, which that GPU samples, as Mesa's Vulkan WSI does.

Client synchronization waits on the primary GPU's node. A screen capture reads the output's own GPU, and a window capture
the GPU of the surface's main output or else the primary GPU. Each GPU
takes its own picture of a closing or resizing window for the outputs it
draws. Renderers on identical GPUs share one pipeline cache file, and
each store replaces the file whole.

The renderer always opens the GPU's render node; the presenter owns each
display device's primary node, and each display device commits on a
display owner of its own, a thread named `display-<card>`. Connector
object IDs repeat across display devices, so an output's identity carries
its display device beside its connector. A pause disables every device's
outputs together, and a resume restores them in one pass. For a display device with no GPU, each
output's frame renders in the GPU's own tiled image and is copied once
into a linear DMA-BUF in host-cached system memory, which the display
device imports and commits behind the copy's sync file. A display device
that cannot import it fails bring-up naming both devices. Off `seat0`,
devices open through libseat's `noop` backend and libinput binds the named
seat.

At [display join](../../desktop/compositor/Sources/CompositorRendererLinux/DisplayDevices.swift)
and on resume, the DRM adapter enables atomic modesetting on the
scanout file before reading its properties. Client capabilities belong
to that open file. A probe through another descriptor cannot enable them.
An unidentified driver fails admission.
[Admission](../../desktop/compositor/Sources/CompositorRendererLinux/drm/DrmCaps.swift)
fixes the clock domain and the evidence each completion supplies.
An ordinary flip can date presentation. On [NVIDIA](../desktop/compositor/compositor-hardware-qualification.md#display-driver-admission)
only an independent image observation can do so. Stock scanout uses
monotonic receipt time, with no refresh prediction, retrace count or
deadline score. It converts color in the renderer. The enhanced path
requires a monotonic clock and the image ABI on every CRTC. Partial
or inconsistent extensions fail admission. Resume must match the admitted driver
and clock. Each binding resolves fresh property IDs and checks the same
ABI before enabling the output. A hardware threshold also requires the
qualified device, mode and independent cursor behavior. Otherwise the
display thread holds the frame until its release time.
Ordinary flip sequence numbers supply no image identity.
Admission alone never establishes that a frame met a retrace.

A display device is open while it shows a display. The DRM
backend keeps a [udev monitor](../../desktop/compositor/Sources/CompositorRendererLinux/drm/DrmNodeMonitor.swift)
of its own on the DRM nodes, created before the session reads its
devices. A hotplug names its device, and only that device is read
again, on the `display-probe` thread, so no driver's probe holds the main
thread or a display owner and no sleeping GPU is polled; a closed device
is opened to be read and closes again. Another seat's devices are never
read. A closed device's displays are proposed from what it offered when
last read or when it closed, so the desktop lists a display that is off,
and showing one opens the device through the seat, gives it a display
owner and starts its GPU's render owner when none runs. Once a device
shows no output, because its last display left or the desktop turned its
displays off, its render owner lets go of its scanout buffers after the
GPU finished every frame, its display owner ends, and the seat releases
and closes its node. A device that opens again takes the place it had, so
its outputs keep their IDs. A device that is removed or stops answering
is gone: its outputs are let go of without asking it, and the other
devices keep presenting. A session named its display devices with
`--display-device` takes no device that arrives later.

`tools/session-testing/install` sets a machine up once, as root, and
`collider setup --install` runs it:

- `bitmeadow-vkms@S-N.service` builds the configfs vkms device
  `bitmeadow-test-S-N` for test seat S with N connectors, each with a writeback connector, and stopping it removes
  the device. A polkit rule lets the developer start and stop that template
  and nothing else, since configfs makes every item root-owned.
- `72-bitmeadow-test-seat.rules` puts the vkms cards and input devices named
  `bitmeadow-test-S-*` on `seat-bitmeadow-test-S`, one of four, and takes back the `seat` and
  `master-of-seat` tags systemd adds, so logind makes no seat of it and no
  greeter or desktop on `seat0` opens its devices. The first process to open
  the vkms card becomes DRM master without a logind session.
- `bitmeadow-test-session@.service` runs the seat tier's session as the user on
  a VT with `PAMName=login`, from a directory only the user can write.

A lane that needs a piece the installation lacks, or an installation older
than `tools/session-testing`, fails naming it.

### The harness

`SessionTestSupport`'s `TestSession` owns a session's life:

- **Start.** Build the display device and the test's uinput keyboard and
  pointer before the session starts, since a sandboxed lane hears no udev
  announcement of a device added later, and unplug any connector the test
  starts without. Start `nucomp session` with a
  private runtime directory, home, and state root, and the Xwayland the
  role installs, as a developer's session has, and wait for the
  `shellReady` milestone. The state root starts with the GPU pipeline
  caches the last session that stopped cleanly left, as a login starts with
  the caches of the login before it; a session with none compiles for
  about four seconds before it is ready.
- **Seats.** The KMS lane runs one test process on each test seat at once.
  Each goes through the suite one test at a time and claims a test before it
  runs it, so four sessions run side by side and a slow test holds up its own
  seat alone. A test meets only its own seat's devices.
- **Stop.** Whether the test body returns or throws, send the supervisor
  SIGTERM, then require that nothing the session started survives and remove
  its display and input devices. A survivor or a remaining device fails the
  test. The harness signals only processes it started, directly or through
  their descendants, and never its parent, the user manager, or anything
  above them; a match it did not start fails the test naming it.
- **Input devices.** Every test device is removed before sending anything
  unless udev recorded it on the seat it was made for, and no test keyboard
  carries a key the machine acts on outside a session: SysRq, power, sleep,
  wake-up, screen lock, or suspend. A seat-tier device exists only while the
  test session is active and checks before each event that the session's VT
  is in front; when it is not, it removes itself unsent and the test fails.
- **Seat tier.** Collider matches the seat lane only by its exact name and
  runs it only after the user confirms at the terminal or passes
  `--interrupt-desktop`; a confirmation at the terminal makes the run
  attended, which checks needing the user's hands require. Afterwards it
  stops any remaining test session and activates the session that was in
  front, even when a test died. The seat tier shows on a display someone
  sits at, so nothing a session test paints may flash: content that
  changes every frame changes by little, at nearly the same brightness.
- **Tiers.** Each test or suite declares `.kmsTier` or `.seatTier`; one that
  declares neither runs on both. The seat tier measures through frame
  reports only, since a capture at 4K stalls the compositor; checks that read
  pixels run on the KMS tier, at 1024×768.
- **Failure output.** The session's log and the last `frames` report.

### Observation

Tests read the control socket's `windows`, `frames`, `watch`, and `capture`
requests (see [session and configuration](#session-and-configuration)), as
`nucomp msg` does. A `watch` event for a model change carries the
presentation that showed it, so a test captures the frame showing it. A
`capture` is `composited`, the frame the output composes next, or
`writeback`, what the display controller scans out of the next frame with
plane offload included. vkms composes a writeback on the CPU in about 150 ms
and holds the display's commits meanwhile, so tests capture settled frames
through writeback and judge motion through frame reports and recordings.

Motion is judged frame by frame. A recording copies every frame an output
presents, and `MotionJudge` checks each between a motion's start and settle
presentations: the content is present with its tab bar along its bottom
edge, every moving edge is at one spring's progress, progress never falls
back, and frame numbers run without a gap. A failing tile keeps its
recording under the temporary directory's `bitmeadow-session-recordings`: the
frames, a timeline naming each failing frame's problems, a contact sheet, and
an `ffmpeg` video.

### System traces

`collider test LANE --trace` and `collider run --trace` record a Perfetto
system trace under `.bitmeadow/traces`; a traced lane never reuses a passing
record. `tools/system-tracing/install` sets the machine up once, as root:
Perfetto's services, the developer's access to the consumer socket and
tracefs's `trace_marker`, and `traced_perf` from Perfetto's pinned release.

The output clock owns the verdict for each primary. Its watch exposes
output, generation, submission, path and outcome with no trace running.
Only an image on its original fixed grid gets a scored physical deadline.
Receipts, unscored images and virtual presentations remain distinct.
Use the [recording contract](../graphics/render-benchmarking.md#recording-contract)
to select additional observations.

- **Markers.** With `BITMEADOW_TRACE_MARKERS=1`, the `Trace` facade's zones,
  integer plots, messages, and frame ranges become atrace markers in
  `trace_marker`, and Skia's trace points
  reach them through the Graphite bridge's `SkEventTracer`. No Perfetto SDK,
  producer thread, or shared memory enters a Bitmeadow process. Use
  `--trace-markers=false` to omit both these writes and the print source.
- **Kernel.** Scheduling, DRM vblank, dma-fence, and CPU frequency and idle
  events, on the same clock.
- **GPU work.** The scanout presenter requests a frame's aggregate elapsed
  time only while tracing. `--trace-passes` additionally requests Vulkan
  timestamps around each render pass. Neither duration locates execution
  on the CPU timeline. The kernel fence signal cannot supply a missing
  endpoint. The device's completion serial governs retirement in every mode.
- **GPU state.** `--trace-gpu-state` requests the clocks, performance state,
  utilization, power, temperature, clock-event reasons and PCIe link
  generation of the GPU the traced work renders on, every 20 ms through
  `nvidia-smi`, as counter tracks on NVIDIA.
- **Call stacks.** With `--trace-stacks`, `traced_perf` samples the session's processes, kitty, and
  every program in a traced lane's products at 1 kHz of CPU time, kernel
  frames included. A sample can
  [stop its thread for milliseconds](../graphics/native-render-qualification.md#closing-snapshot-command-replay),
  so keep this separate from deadline checks.

## Verification boundary

Agent-runnable verification uses the installed `collider` command, whose
workspace launcher derives the host environment and refreshes its release
executable when the active checkout's Git/toolchain source fingerprint changes.
The lifetime suites exercised teardown with outstanding work. The
recorded runs did not establish disposal after actual device loss or
a complete seat shutdown without a shell host outliving its run. Keep
these separate from simulated failures.

Hardware qualification, device
installation, compositor launch, and interactive sessions remain explicit
user-run handoffs. Two color checks have not run: a Bitmeadow
application under KWin's color management, compared with the same
application under Bitmeadow, which needs a KWin session; and a fullscreen
Bitmeadow application scanning out directly on the seat tier. Current execution plans and their dependency order are
indexed in [README.md](../README.md).
