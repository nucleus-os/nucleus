# Linux application host plan

Status: active. Phases 1 and 2 are complete. Resume at Phase 3 in the [desktop execution order](../../README.md#linux-applications-and-desktop).

## Invariant

Build on the [host boundaries](../../architecture/bitmeadow-runtime-architecture.md#platform-and-backend-independence). Keep window operations independent of Wayland dispatch.
Test each new capability in both the application and embedded host paths
where supported. Document any public Linux-specific types in the SDK audit.

On Linux, `@main struct MyApp: App` launches a standard Wayland client with no
host-installation code, exactly as it launches an AppKit application on macOS.
The application runs under any compositor that implements xdg-shell, the
Bitmeadow compositor included, and its windows, input, text input, clipboard,
and external images behave as they do on macOS.

The main actor is the main thread, as it is under AppKit. Every Bitmeadow process
on Linux that runs the main actor (an application, the shell, the compositor,
the session supervisor) enters it through `LinuxMainRunLoop`, which services
libdispatch's main queue on the main thread through the run-loop interface
CoreFoundation uses. None calls `dispatchMain()`, which on Linux parks the
main thread and lets worker threads drain the main queue, so consecutive main
actor jobs would run on different threads.

The shell drives `BitmeadowDesktopHost` from its own loop and never goes
through `App.main()`. The application host is built on the same
`BitmeadowDesktopHost`, renderer, and reactor, so the shell and a standalone
application share one Wayland client stack.

The main-loop description below records the current implementation.
The [connection reactor](../../architecture/bitmeadow-runtime-architecture.md#application-frame-handoffs)
gives both hosts the same independent display reactor. Preserve the main thread for UI work and
apply the [application frame handoffs](../../architecture/bitmeadow-runtime-architecture.md#application-frame-handoffs)
to window events, configure decisions and presentation. Run the
[Linux checks](../../graphics/application-render-qualification.md#linux-connection-and-transactions)
for both hosts.

## Phase 1 — Present scenes as xdg-shell windows

Status: complete. `LinuxHostPresentationTests` passed the gate, including every
UI frame running on the main thread, in protected-main run 47876933885 on `6f231fa7`.
`collider test gpu-drm.linux-x86_64` passes on both render nodes of an Ubuntu
26.10 developer machine with NVIDIA's 620 driver, and the presentation test
passes 22 consecutive runs, 12 of them with an empty shader cache.

`LinuxHost` conforms to `PlatformAppHost` over `BitmeadowDesktopHost`, in
the window-client layer beside `BitmeadowWindowClientHost`, and `Bitmeadow`
selects it as the default host on Linux the way it selects `MacHost` on
macOS. It hard-requires xdg-shell, `wp_viewporter`, and
`wp_fractional_scale_manager_v1`, which every current compositor provides.

- Each presented scene is one `BitmeadowDesktopWindow`: title and application
  ID (the executable's name) from the request, configure and resize, and
  close requests that end the scene. Its buffers render at the logical
  size times the compositor's preferred scale and the surface's viewport
  displays it at the logical size, so fractional scales are sharp.
- The standalone main loop starts before asynchronous desktop host
  construction. [Discovery](../../architecture/bitmeadow-runtime-architecture.md#presentation-clocks)
  and runtime share the host reactor. Once the scenes are ready, the
  UI io_uring reactor waits on delivery and render eventfds and a signalfd for
  SIGINT and SIGTERM. Each due window samples its scene's `requestFrames`
  callbacks at the target from its own [surface clock](../../architecture/bitmeadow-runtime-architecture.md#presentation-clocks).
  Wayland feedback supplies no submission deadline. The process
  exits when its last window closes, on a signal, or when the compositor
  goes away.
- Rendering uses `BitmeadowWindowClientRenderEngine` on Vulkan, as the shell
  does. Both publish immutable scenes to a dedicated render thread. Frame
  callbacks, feedback and release events go directly from the connection
  to this thread. Both hosts await shutdown before process exit.
  Use the [per-buffer synchronization contract](../../architecture/bitmeadow-runtime-architecture.md)
  on the compositor's main device. A Wayland host needs DMA-BUF feedback
  and either explicit syncobj points or DMA-BUF reservation fence transfer.
  The shell and the host share the render wake and the signal
  descriptors from the window-client layer.

Gate: a `gpuDRM_` test launches a real `@main` application as a child
process connected to the compositor's Wayland runtime through
`WAYLAND_SOCKET`, observes it run frames in a configured window at the
output's 1.5 fractional scale, and sees it exit with status 0 on SIGTERM. The
separate process exercises the actual entry point, display descriptor
transfer and signal handling. A same-actor peer also completed registry
discovery while startup was suspended. Every UI frame the
application reports ran on the main thread. The compositor fixture now
composites through the session's renderer onto offscreen outputs, and
`gpuDRM_anAppWindowsPixelsReadBackFromItsOutput` reads the application's
window back from its output at 1.5.

## Phase 2 — Input, text input, clipboard, and cursor

Status: complete. `SeatInputPathTests` drive pointer, scroll, keys, touch, a
pen, a pinch, and a hold through the headless compositor's seat into a client
window's views, including a hold stopping a fling, and copy in one client
window and paste in the next one focused; `MacInputTranslationTests` observe
`mayBegin` arriving as that phase. `collider test gpu-drm.linux-x86_64`,
`UITests` on Linux and macOS, and `MacHostTests` pass.

The application host binds one `BitmeadowDesktopSeat` for every window, and the
input router delivers each event to the scene of the window whose surface it
arrived on. Applications copy and paste through the core `wl_data_device`
selection (`BitmeadowDesktopSelectionAdapter`), which confined clients have;
`ext-data-control` stays the shell's and clipboard managers'. Building the
gate corrected the compositor in two places: a pen's tip and buttons now
report surface-local positions, as its motion does, and a released key,
button, or touch still authorizes a selection or an activation token, since
applications copy on release and asynchronously. A host's `pointerEntered`
now reaches the view under the pointer once, and its `pointerExited` leaves
the tracked view, so the next arrival enters it again.

Seat input from `WindowClientInput` reaches BitmeadowUI as the same
`Event` values the macOS host produces: pointer, scroll, and keys with xkb
keymaps and repeat. Touch from `wl_touch` arrives as touch events, and stylus
input from the tablet protocol (`zwp_tablet_manager_v2`) as pointer events
carrying their tool and pressure. Trackpad gestures arrive through
pointer-gestures: a pinch as `magnify` and `rotate` events with their phases,
because Wayland's pinch carries scale and rotation together, and a hold as a
scroll in a new `mayBegin` phase. The macOS host forwards AppKit's `mayBegin`
in the same phase instead of dropping it, so on both hosts fingers landing on
a trackpad stop a scroll view's fling. Text input uses text-input-v3, the
clipboard uses `WindowClientPasteboard`, and cursors use
cursor-shape-v1.

Frame pacing and input coalescing follow the presentation clocks of the
[runtime architecture](../../architecture/bitmeadow-runtime-architecture.md#presentation-clocks): each surface renders
by its own frame callback, never inside a blocking present, and continuous
input reaches a scene once per frame.

Gate: integration tests drive each input path (pointer, scroll, keys, touch,
stylus, pinch, and hold) through the headless compositor's virtual seat and
observe the view tree's responses, including a hold stopping a fling; the
macOS translator's tests observe `mayBegin` arriving as that phase.

## Phase 3 — External images over DMA-BUF

The [Linux presentation contract](../../architecture/bitmeadow-runtime-architecture.md#rendering-and-presentation)
owns the GBM window pool. Keep producer images independent
of that pool. A producer's release follows its last reader even when the
window it appears in is still on screen. Preserve the separate ownership
prerequisite below.

The [Linux application render owner](../../../platforms/linux/window-client/Sources/WindowClientRender/RenderOwner.swift)
imports and retires producer buffers. Admission takes copies of up to four
plane descriptors and one optional acquire fence. The host reserves at most
64 external frame handlers and returns them on the UI actor. Qualify
producer-specific admission and release before extending imports.

`ExternalImageView` presents frames a producer renders outside BitmeadowUI as
DMA-BUF imports with explicit synchronization, the Linux counterpart of the
macOS Metal shared-event path. The producer API mirrors `MetalImageFrame`:
the frame names its buffer, the point composition may sample it, and the
point the producer may reuse it.

Gate: a test producer's frames composite between sibling views and are
released after the composition that sampled them, as the macOS external-image
tests require, read back from the producing application's window through the
compositor fixture. Hold one producer's acquire point while animating a
second window. Replace a surface with an import outstanding, then deliver
the old completion. Verify the healthy window progresses and each release
belongs to the correct generation, including on disconnect.
