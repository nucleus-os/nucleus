# Screen capture and recording plan

Status: active. Phase 1 is complete; Phase 2 is next.

## Invariant

One compositor-owned capture engine produces output and toplevel frames from
the composed GPU-resident scene. Wayland capture protocols, portals, PipeWire,
screenshots, and recording are adapters over that engine, never separate
readback pipelines.

## Current disposition

Compositor-owned capture scheduling, damage tracking, GPU-backed frame
production, and the `wlr-screencopy` adapter are implemented with focused
tests. Every output capture is a frame copy recorded in the frame's own
submission. The plan resumes with the modern image-capture protocol family,
recordings, and external publication. Do not create another capture owner or
renderer readback pipeline.

## Phase 1 — Frame copies that cost the compositor no main-thread work

Complete. A capture is part of a frame. The renderer keeps the copies asked of
each output and hands them to the output's next frame; an output with copies
waiting renders even when nothing changed. Each copy names a destination, a
source region in output pixels, the size the GPU scales to, and the cursor to
draw:

- A composited frame draws its copies in its own recording, after presenting,
  from the composed image.
- A frame that scans a client buffer out directly copies that buffer in a
  submission of its own, consuming the acquire the frame would have dropped.
  An active capture no longer blocks direct scanout.
- A pass that draws nothing new copies what the output shows: its composed
  image or the client buffer it still scans out.

A client DMA-BUF is drawn into directly, complete at the submission's serial.
Shared memory, the control socket's memfd, is read back from the GPU into a
worker that writes it off the main actor. A `wl_shm` buffer takes its rows on
the main actor, under libwayland's single-threaded access guard. The
Wayland runtime's `FrameCopyScheduler` pairs each copy with the submission of
the frame that took it, at the end of the render pass, and delivers it with
that submission's presentation: `wlr-screencopy`'s `ready` carries the
presentation time, and the control socket's `capture` carries the
presentation's sequence and time. The Skia readback of the last composed
image, the screencopy wait for a later submission, and the main-thread memfd
copy are deleted.

Gate evidence: `gpuDRM_frameCopiesCostAt4KLessThanARefresh` on the RTX 4070 Ti
renders 3840×2160 frames with and without a shared-memory copy; each copy adds
less than one 120 Hz refresh to the frame's main-thread time and holds that
frame's pixels. The same test copies a directly scanned-out client buffer and
matches its color, and copies an unchanged frame without presenting one.
`FrameCopySchedulerTests` covers the pairing in both report orders, a late
submission report, unchanged and discarded frames, cancellation, and output
removal.

## Phase 2 — Complete modern Wayland capture adapters

Audit the capture engine and the `wlr-screencopy` adapter against current
ownership, cancellation, source-removal, resize, cursor, damage, SHM, DMA-BUF,
and teardown contracts. Add `ext-image-copy-capture-v1` with the output and
toplevel image-capture sources over the same frame copies: a session states
its buffer constraints, and each frame reports its damage and presentation
time.

Gate: wire and behavior tests cover output and toplevel sources, malformed
clients, source replacement, backpressure, cancellation, and teardown.

## Phase 3 — Recordings of every presented frame

The control socket's `record` copies every frame an output presents, scaled on
the GPU (to 960 pixels wide by default), into a ring of shared-memory buffers
the client reads, until it stops. Each frame carries the presentation it
showed, so a recording lines up exactly with the control socket's event
stream. `nucleus msg record` writes a recording to a directory: its frames and
a `timeline.json` of each frame's presentation beside the events around it.
A reader that falls behind loses frames it is told about, never the
compositor's pacing.

Gate: a recording of kitty tiling at 4K and 120 Hz on the seat tier holds
every presented frame while the compositor presents every refresh.

## Phase 4 — Add PipeWire and portal publication

Publish DMA-BUF-backed PipeWire streams and implement the
xdg-desktop-portal backend with user-visible source selection in the shell. The
compositor provides capture authority; the shell provides UI; the portal owns
application mediation.

Gate: a portal consumer receives frames without CPU copies and loses access
immediately when the session is revoked.

## Phase 5 — Add screenshot and encoded recording consumers

Implement screenshots as bounded asynchronous readback and encoding consumers.
Implement recording through hardware Vulkan Video where qualified, with an
explicit unsupported result otherwise. Audio enters through PipeWire and is
synchronized at mux time.

Gate: sustained recording preserves frame pacing, bounds memory, handles
dropped consumers, and produces timestamp-correct media.

## Phase 6 — Qualify hardware and security

Exercise protected-content policy, consumer crashes, revocation, and long
recordings in hosted CI. Multi-output capture, direct-scanout transitions,
hotplug, and suspend on physical hardware run as seat-tier scenarios of the
[native session testing plan](native-session-testing-plan.md), which owns
physical DRM and session qualification.
