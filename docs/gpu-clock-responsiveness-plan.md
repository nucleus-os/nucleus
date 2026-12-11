# GPU clock responsiveness plan

Status: active. Phases 1 and 2 are complete, Phase 2 but for its traced
check on a driver that implements fence deadlines; Phase 3 is next.

## Invariant

The first frame of motion after idle meets its deadline. A GPU's clocks fall
while the desktop is idle, and the compositor raises them before the work it
must deliver on time, through the driver's own mechanism, rather than holding
them high all the time. Idle power stays at the driver's idle level whenever
nobody is using the desktop.

## State today

A traced seat run on the RTX 4070 Ti (driver 620.73.04) driving a 4K 120 Hz
monitor shows each tile that follows a quiet stretch beginning on idle
clocks:

- the GPU sits at P8, graphics at 210 MHz and memory at 405 MHz, and a 4K
  composite takes 66 to 94 ms of GPU time against 1.2 ms at P0;
- the driver leaves P8 about 400 ms after the work begins, then holds P3 with
  graphics at 210 to 390 MHz for about 500 ms more, where composites take 6
  to 10 ms against an 8.3 ms refresh;
- only then does it reach P0 at 2625 MHz.

So for close to a second of every motion after idle, frames miss their
deadlines. Each composite takes 60 to 80 times longer at P8 than at P0,
against a graphics clock ratio of about 12, which points at the memory clock
as much as the graphics clock.

The kernel's mechanism for this is a dma-fence deadline
(`SYNC_IOC_SET_DEADLINE`, kernel 6.3): a waiter tells the fence's driver when
it needs the fence signaled, and a driver that implements `set_deadline`
raises its clocks to meet it. i915, xe, and msm implement it. NVIDIA's open
kernel modules do not, and NVIDIA offers no other unprivileged clock
interface on Wayland: Vulkan's `VK_NV_low_latency2` boost needs a swapchain,
which the compositor does not present through, and the driver's application
profile keys hold no power setting. The one control is a locked clock range
(`nvidia-smi --lock-gpu-clocks`, NVML's `nvmlDeviceSetGpuLockedClocks`),
which only root may set. Users commonly set a permanent floor that way,
which costs idle power all the time.

## Phase 1: Measure the clock floor

On the RTX 4070 Ti, with `tools/system-tracing`'s `gpu-clock-floor`, which the
developer may run as root to set or clear a graphics and memory floor on the
display GPU alone, measure through traced seat runs and `nvidia-smi`
sampling at 5 ms:

- how long a floor set while the GPU is at P8 takes to raise its clocks, and
  how long clearing it takes to let them fall;
- each tile's first composites after idle under a graphics floor of 600,
  900, 1200, and 1800 MHz, alone and with a memory floor, to find the lowest
  floor that meets an 8.3 ms deadline at 4K;
- idle power with that floor held and with none.

Gate: the measurements recorded here, and the floor and its hold policy
chosen from them. If no floor that idles near the driver's own idle power
meets the deadline, this plan says so and stops at Phase 2.

Complete. On the RTX 4070 Ti at 3840×2160 and 120 Hz, traced runs of the
seat tier's kitty motion test, whose tiles each start after the GPU idled:

| Floor (graphics, memory) | Composites | Over 8.3 ms | Slowest | Idle power held |
|---|---|---|---|---|
| None (P8: 210, 405 MHz) | 338 | 39 | 99.6 ms | 12.3 W |
| 900 MHz, none (memory 810) | 392 | 38 | 33.9 ms | 18.9 W |
| 1500 MHz, none | 375 | 51 | 30.1 ms | |
| None, 5001 MHz | 432 | 35 | 11.2 ms | 21.2 W |
| 900 MHz, 5001 MHz | 483 | 0 | 3.9 ms | 22.9 W |

- **Both clocks.** A graphics floor alone, at any height, leaves the memory
  at P5's 810 MHz and composites over budget; a memory floor alone leaves
  them at up to 11 ms. 900 MHz graphics over 5001 MHz memory, the lowest
  supported memory clock above P5's, meets every deadline.
- **Its cost.** Held on an idle desktop, that floor draws 10.6 W more than
  P8, so it is held only while the desktop is in use.
- **How fast.** A floor set at P8 raises the clocks within 70 ms of the
  request, which is `nvidia-smi`'s own start-up time; clearing it lets them
  decay to P8 over about 1.7 s.

The floor for the RTX 40 series is therefore 900 MHz graphics over 5001 MHz
memory. The compositor takes its lease on the first input event after quiet,
which for a keyboard action is the modifier's press, ahead of the key that
starts the motion, and holds it until input and every output have been
quiet for 5 s, so a run of actions keeps it and a desktop left alone returns
to P8 seconds later.

## Phase 2: Fence deadlines on every driver

Every fence the compositor waits on to present a frame carries that frame's
deadline: a client buffer's acquire fence, from its syncobj point or the
sync file exported from its DMA-BUF, and the composite's own render fence.
The compositor sets `SYNC_IOC_SET_DEADLINE` to the frame's latch time when it
begins waiting. Drivers that implement deadlines raise their clocks for it,
and others ignore it.

Gate: the GPU lane's fixture and the KMS tier present unchanged, and on a
driver that implements deadlines (a hosted or developer machine with Intel
graphics) a traced run shows the first composite after idle meeting its
deadline.

Complete but for that traced check, which needs a machine with such a
driver. A commit's readiness asks its DMA-BUF's implicit fences, through the
sync_file it exports, or its syncobj acquire point, through a wait that times
out at once with `DRM_SYNCOBJ_WAIT_FLAGS_WAIT_DEADLINE`, to signal by the
earliest next latch of the outputs its surface is on, or the primary
output's. The composite's own render fence needs nothing: the kernel's
atomic helpers already give a plane's in-fence the vblank it aims at.
`aCommitWaitsUntilItsBufferFinishesRendering` checks that the deadline a
commit hands the renderer is its output's next latch; the compositor and
Linux host suites, both GPU lanes, and the KMS tier pass unchanged on the
RTX 4070 Ti, whose driver ignores the hint.

## Phase 3: A performance lease where the driver needs one

Where the driver offers only a privileged clock control (NVIDIA today), the
Linux package installs `nucleus-gpu-performance`, a socket-activated system
service. It holds a clock floor on a GPU while any client holds a lease on
it:

- **Who may hold one.** A process of a user whose logind session is active
  on the seat that owns the GPU, checked from the socket's peer credentials
  on every lease. The lease names the GPU by its render node; the service
  maps it to the device and refuses any other.
- **Lifetime.** A lease is the connection. Closing it, or the process dying,
  releases it, so a crashed compositor never leaves the floor held. The
  floor clears when the last lease is released, and the service exits when
  idle.
- **What the compositor holds.** Following the input boost that phone
  platforms apply on touch, the compositor takes its lease on the first input
  event, client commit, or animation after the outputs went quiet, and
  releases it once every output has been idle for the hold time Phase 1
  chose. Typing, pointing, and motion keep the clocks up; a desktop nobody
  uses idles at the driver's own level.
- **Which floor.** Phase 1's floor, per GPU generation, from a table the
  service carries; a GPU it does not know gets none.

The service is part of the session's trusted computing base, so it stays
small: it takes no arguments from the client beyond the render node, sets
only the floor from its table, and logs each change.

Gate: a traced seat run in which every tile, including the first after a
quiet stretch longer than the driver's idle timeout, presents at every
refresh at 4K 120 Hz; idle power with no lease equal to the driver's own;
and a fixture test that a killed lease holder releases the floor.

## Phase 4: Durable documentation

Move the deadline rule, the lease's contract, and its authorization into the
[runtime architecture](nucleus-runtime-architecture.md), and the service into
the Linux package's contents. This plan is then complete.
