# Screen capture and recording plan

Status: active. Phases 1 through 3 are complete; Phase 4 is next.

## Invariant

One compositor-owned capture engine produces output and toplevel frames from
the composed GPU-resident scene. Wayland capture protocols, portals, PipeWire,
screenshots, and recording are adapters over that engine, never separate
readback pipelines.

## Current disposition

Compositor-owned capture scheduling, damage tracking, GPU-backed frame
production, and the `wlr-screencopy` adapter are implemented with focused
tests. Every output capture is a frame copy recorded in the frame's own
submission, and `wlr-screencopy` and `ext-image-copy-capture-v1` share one
output capture path. Recordings take every frame an output shows. The plan
resumes with external publication. Do not create another capture owner or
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

Complete. Every capture protocol is an adapter over the frame copies:

- `ext-foreign-toplevel-list-v1` lists the desktop's application windows under
  identifiers every client shares for a window's lifetime, follows their
  titles and app ids, and reports their closing.
- `ext-image-copy-capture-v1` captures outputs and listed windows. A session
  states its buffer size, the `wl_shm` formats, and the DMA-BUF device and
  modifiers the renderer imports; it resends them when the source changes
  size and fails a frame whose buffer no longer fits. A session on an output
  that is removed or a window that closes stops.
- An output frame after the first waits for a change and does not force a
  frame of its own; a cursor move releases it when cursors are painted. The
  renderer numbers each output's shown frames and reports each frame's damage
  in output pixels, so a frame reports exactly what changed since the
  client's previous frame, its cursor's old and new rectangles included, or
  the whole buffer when frames were skipped. `wlr-screencopy`'s
  `copy_with_damage` takes the same path, per manager binding.
- A window frame is a layer copy: the renderer draws the window's layer
  subtree as it is now, at its output's scale, offscreen over transparency,
  and copies it in a submission of its own. A frame after the first waits
  until the window's client commits or its layout changes.
- Cursor sessions are accepted and report no cursor image: cursors are drawn
  into frames when a session asks for them.

Gate evidence: `ExtImageCopyCaptureTests` covers buffer constraints, a first
frame and a waiting second frame with its exact damage, skipped frames, output
removal, duplicate frames, window sessions that copy their layers and wait
for their own window, and a closing window. `ExtForeignToplevelListTests`
covers shared identifiers, titles, closing, and stopping.
`FrameCopySchedulerTests` covers waiting copies and damage across frames. On
the RTX 4070 Ti, `gpuDRM_frameCopiesCostAt4KLessThanARefresh` shows a waiting
copy draws no frame of its own, takes the next changed frame with that frame's
damage, and that a layer copy holds its subtree over transparency.

## Phase 3 — Recordings of every presented frame

Complete. The control socket's `record` copies every frame an output shows,
scaled on the GPU (960 pixels wide by default, even dimensions at the output's
aspect), into a ring of shared-memory slots: one memfd the response carries,
a header page of one state word per slot, then the slots. The compositor
claims a free slot before a copy writes it and the reader releases it once
read, each with release and acquire ordering, so neither touches rows the
other owns.

A recording keeps one frame copy waiting for the output's next changed frame;
the render pass whose frame takes it queues the next, so every frame the
output shows takes a copy, composited or scanned out directly, and an idle
output records nothing and draws nothing extra. Each frame arrives on the
connection as `recorded-frame` with its slot, the output's frame number, and
its presentation. A frame that finds every slot held is not copied: the next
frame's number shows the gap, and the compositor never waits for the reader.
The session forwards frames to the client and stops the recording when the
client closes its connection; a client whose socket fills is ended with
`watchOverflow`.

`nucleus msg record <output> <directory>` writes `frames.bgra`, the frames
back to back in a layout `ffmpeg -f rawvideo -pixel_format bgra` reads, and
`timeline.json`: each frame's position, number, and presentation, the frames
lost, and the session's events while it recorded. The session tests'
`TestRecorder` holds a recording's frames as captures.

Gate evidence: `aRecordingHoldsEveryFrameKittyTilesThrough` records kitty
through six tiles on the KMS tier and on the seat tier at 3840×2160 and
120 Hz: no frame is lost, every frame carries its presentation, the output
presents at every refresh with at most one missed deadline, and the last
frame shows kitty where its window rests. `ControlProtocolTests` hands a ring
slot between the two sides. `NucleusLinuxSessionTests` runs `nucleus msg
record` through the real supervisor and writes the frames and a timeline that
counts the lost frame.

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

The first copies a recording takes after the GPU sat idle cost 30 to 50 ms
of GPU time at 4K, against 0.7 ms once it is busy: a system trace shows the
GPU still at its idle performance state then. Qualification measures a
recording's copies once the
[render concurrency and presentation pipeline plan](render-concurrency-and-presentation-pipeline-plan.md)
keeps the GPU's clocks up across motion.
