# Linux application host plan

Status: active.

## Invariant

On Linux, `@main struct MyApp: App` launches a standard Wayland client with no
host-installation code, exactly as it launches an AppKit application on macOS.
The application runs under any compositor that implements xdg-shell, the
Nucleus compositor included, and its windows, input, text input, clipboard,
and external images behave as they do on macOS.

The main actor is the main thread, as it is under AppKit. Every Nucleus process
on Linux that runs the main actor (an application, the shell, the compositor,
the control service) enters it through `LinuxMainRunLoop`, which services
libdispatch's main queue on the main thread through the run-loop interface
CoreFoundation uses. None calls `dispatchMain()`, which on Linux parks the
main thread and lets worker threads drain the main queue, so consecutive main
actor jobs would run on different threads.

The shell drives `NucleusDesktopHost` from its own loop and never goes
through `App.main()`. The application host is built on the same
`NucleusDesktopHost`, renderer, and reactor, so the shell and a standalone
application share one Wayland client stack.

## Phase 1 — Present scenes as xdg-shell windows

Status: complete. `LinuxHostPresentationTests` passed the gate, including every
frame running on the main thread, in protected-main run 47876933885 on `6f231fa7`.
`collider test gpu-drm.linux-x86_64` passes on both render nodes of an Ubuntu
26.10 developer machine with NVIDIA's 620 driver, and the presentation test
passes 22 consecutive runs, 12 of them with an empty shader cache.

`NucleusLinuxHost` conforms to `PlatformAppHost` over `NucleusDesktopHost`, in
the window-client layer beside `NucleusWindowClientHost`, and `Nucleus`
selects it as the default host on Linux the way it selects `NucleusMacHost` on
macOS. It hard-requires xdg-shell, `wp_viewporter`, and
`wp_fractional_scale_manager_v1`, which every current compositor provides.

- Each presented scene is one `NucleusDesktopWindow`: title and application
  ID (the executable's name) from the request, configure and resize, and
  close requests that end the scene. The swapchain renders at the logical
  size times the compositor's preferred scale and the surface's viewport
  displays it at the logical size, so fractional scales are sharp.
- `run()` drives the shell's loop on the main actor, on the main run loop: the
  io_uring reactor
  waits on the Wayland display, the eventfd render wake, and a signalfd for
  SIGINT and SIGTERM, and a frame renders when something changed, paced to
  the fastest output's refresh. Each frame samples every scene's
  `requestFrames` callbacks at the predicted presentation time. The process
  exits when its last window closes, on a signal, or when the compositor
  goes away.
- Rendering uses `NucleusWindowClientRenderEngine` on Vulkan, as the shell
  does. The shell and the host share the render wake and the signal
  descriptors from the window-client layer.

Gate: a `gpuDRM_` test launches a real `@main` application as a child
process connected to the compositor's Wayland runtime through
`WAYLAND_SOCKET`, observes it run frames in a configured window at the
output's 1.5 fractional scale, and sees it exit with status 0 on SIGTERM. The
application is a separate process because connection setup and Vulkan
swapchain creation block on the compositor the test serves. Every frame the
application reports ran on the main thread. Reading back the
presented pixels needs a compositor fixture that composites client buffers,
and lands with Phase 3's DMA-BUF import.

## Phase 2 — Input, text input, clipboard, and cursor

Status: active.

Seat input from `NucleusWindowClientInput` reaches NucleusUI as the same
`Event` values the macOS host produces: pointer, scroll, and keys with xkb
keymaps and repeat. Touch from `wl_touch` arrives as touch events, and stylus
input from the tablet protocol (`zwp_tablet_manager_v2`) as pointer events
carrying their tool and pressure. Trackpad gestures arrive through
pointer-gestures: a pinch as `magnify` and `rotate` events with their phases,
because Wayland's pinch carries scale and rotation together, and a hold as a
scroll in a new `mayBegin` phase. The macOS host forwards AppKit's `mayBegin`
in the same phase instead of dropping it, so on both hosts fingers landing on
a trackpad stop a scroll view's fling. Text input uses text-input-v3, the
clipboard uses `NucleusWindowClientPasteboard`, and cursors use
cursor-shape-v1.

Each surface paces its frames by its own `wl_surface.frame` callback, the
compositor's statement that the surface's last frame was used, rather than by
the fastest output's refresh. The host requests the callback before the
swapchain present commits the frame and renders the surface again only after
the callback completes. The main thread therefore never waits inside the Vulkan
WSI, whose FIFO present blocks in libwayland until the compositor completes the
previous frame, and a window the compositor withholds callbacks from, because
it is occluded or on another workspace, stops rendering while its loop keeps
serving input, signals, and the display. The shell's `NucleusDesktopHost` loop
paces the same way.

Gate: integration tests drive each input path (pointer, scroll, keys, touch,
stylus, pinch, and hold) through the headless compositor's virtual seat and
observe the view tree's responses, including a hold stopping a fling; the
macOS translator's tests observe `mayBegin` arriving as that phase. An
application whose compositor withholds frame callbacks renders no frame past
its swapchain's images and still exits with status 0 on SIGTERM.

## Phase 3 — External images over DMA-BUF

Status: deferred until Phase 2 is complete.

`ExternalImageView` presents frames a producer renders outside NucleusUI as
DMA-BUF imports with explicit synchronization, the Linux counterpart of the
macOS Metal shared-event path. The producer API mirrors `MetalImageFrame`:
the frame names its buffer, the point composition may sample it, and the
point the producer may reuse it.

Gate: a test producer's frames composite between sibling views and are
released after the composition that sampled them, as the macOS external-image
tests require, and the compositor fixture reads back the pixels of an
application window, which completes Phase 1's gate.
