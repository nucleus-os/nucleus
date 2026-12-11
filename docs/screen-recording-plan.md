# Screen capture and recording plan

Status: active. Phase 1 is next.

## Invariant

One compositor-owned capture engine produces output and toplevel frames from
the composed GPU-resident scene. Wayland capture protocols, portals, PipeWire,
screenshots, and recording are adapters over that engine, never separate
readback pipelines.

## Current disposition

Compositor-owned capture scheduling, renderer capture work, damage tracking,
direct-scanout suppression, GPU-backed frame production, and the
`wlr-screencopy` adapter are implemented with focused tests. The plan resumes
with frame copies recorded in the frame's own submission, then the modern
image-capture protocol family, recordings, and external publication. Do not
create another capture owner or renderer readback pipeline.

## Phase 1 — Frame copies that cost the compositor no main-thread work

A capture is part of a frame. Today a composited capture reads the output's
last composed image back through Skia, and the main thread copies the pixels
into the memfd it hands over: at 4K that holds the compositor 40 to 100 ms,
and a test sampling the screen that way misses what one frame showed.

The renderer takes a list of copies for an output's next presented frame.
Each names a destination (a client's DMA-BUF, or shared memory imported into
the GPU as host memory), a source region, and the size to scale to. The
frame's own submission records each copy after composing, from the composed
image, or from the client buffer when the frame scans one out directly, and
the frame's fence completes it. A copy reports the presentation of the frame
it copied. The control socket's `capture` and the `wlr-screencopy` adapter
issue frame copies; the Skia readback path and the main-thread copies are
deleted.

Gate: a 4K composited capture holds the compositor's frame for no more than
one refresh, and a capture of a frame scanned out directly matches the client
buffer it showed.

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
