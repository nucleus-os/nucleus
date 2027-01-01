# Native render qualification

Compare the same visible result and every obligation it carries. A
faster recording that delays presentation, loses a capture, changes an
edge or moves work to another process fails. Qualify an operation on a
particular backend and workload. Keep an independent reference for its
semantics.

This document holds the checks to keep running on the native renderers,
their latest results, the rules the experiments settled and what stays
unmeasured. Repository history holds the experiment records. Use
[driver-managed clocks](../architecture/bitmeadow-runtime-architecture.md#gpu-clocks)
and the [render measurement rules](render-benchmarking.md). Measure time
on the physical display the GPU drives, and record the mode, devices,
driver, clock state and background load.

## Maintained checks

Run the lanes an edit reaches. Select the display GPU's render node with
`BITMEADOW_TEST_DRM_RENDER_NODE` for the Linux GPU lanes. The renderer
tests require zero validation errors. Headless and virtual runs judge
correctness only. Coordinate the seat before a physical lane runs.

### Incremental scene and display checks

Run these controls as each owner changes and keep the earlier ones
passing. Use [both scenes](application-render-qualification.md) and
stepped time. Count work at the boundary where it should disappear. They
make no timing claim. Compare each [per-output plan](rendering-architecture.md#per-output-frame-plans)
with the [full walk](../../frameworks/rendering/Tests/FramePlanningTests/FrameCompositionTests.swift)
and a cold redraw. A change in tree order, a changed filter and
uncertain coverage still take the full walk.

| Control | Sources | Must show |
| --- | --- | --- |
| Animation samples | [Compiler](../../frameworks/rendering/Tests/FramePlanningTests/CompiledSceneTests.swift), [scroll](../../frameworks/rendering/Tests/RuntimeGraphTests/ScrollMotionTests.swift) and [repair](../../desktop/compositor/Tests/CompositorRendererLinuxTests/RepairPixelTests.swift) tests | Moving one layer and a linked follower among 128 or 1,024 layers visits two records, two more to restore the model, none on its repeat and three when a model edit follows a sample. Each result equals a fresh walk, and repaired pixels equal a full redraw, through nested and looping motion, changed scroll input, cancellation, skipped revisions, removal and reused layer IDs. Two held samples read in reverse order change nothing. Retained storage returns to its steady bound |
| Display submissions | [Request histories](../../desktop/compositor/Tests/RenderServerRuntimeTests/FrameRequestTests.swift), [copy tests](../../desktop/compositor/Tests/CompositorWaylandRuntimeTests/FrameCopySchedulerTests.swift) and the [presentation failure cases](../desktop/compositor/compositor-hardware-qualification.md#presentation-failure-cases) | Exactly one commit slot, feedback outcome and release per owed use and none after release, through reused serials, reordered, duplicate and missing events, late readers, direct scanout, refusal after GPU work, lock, suspension and device loss. Old events cannot alter a new binding |
| Clock replay | [Timeline](../../desktop/compositor/Tests/CompositorServerTests/RefreshTimelineTests.swift) and [clock](../../desktop/compositor/Tests/CompositorServerTests/PresentationClockTests.swift) tests | Identical demands, times, credits, costs and timeline updates give identical targets, starts, deadlines, actions and cost history, across fixed and variable refresh, idle expiry, stale cursor predictions, binding waits, retries and rebind. A waiting cursor can move at once. The [start rule](#one-start-rule) holds |
| Two outputs | [Clock steps](../../desktop/compositor/Tests/RenderServerRuntimeTests/OutputClockTests.swift) at different rates | With one output animating, the still one has zero clock wakes, requests, preparations and commits, also with a capture, a callback and cursor motion there. A window that crosses the boundary and back, with a shadow reaching across, a covered source sampled by glass, delayed entry and a blocked destination, equals full evaluation on both. Changing layout and lock state, removing the last output and attaching another lose no work and leave no stale acknowledgment or wakeup |
| Frame planning | `collider test FramePlanningTests.linux-x86_64 --filter FrameDamageTests/removedLayersKeepTheirSideOfTheSurvivingFilter`, the [sibling control](../../frameworks/rendering/Tests/FrameExecutionTests/IncrementalPlanningTests.swift), the [ledger](../../frameworks/rendering/Tests/RenderModelTests/SnapshotStorageTests.swift) and the large table of the [layout qualification](../frameworks/ui/native-layout-qualification.md) | Removing 4,096 appearances around a surviving filter takes one pass. Moving one layer between two groups costs one visit, one operation lowered, one coverage check, two appearances compared and one command tested, with 128 and 4,096 siblings. One paint replacement per leaf detaches no layer record, visits nothing, lowers and copies no command, changes 120 handles among 1,920 layers and tests at most 150 candidates. The ledger allocates only pages and drains. The table takes zero full plans, one rebind per changed label and at most 16 further candidates on every warmed step on both GPUs |
| Retained plans on a GPU | [GPU check](../../integration-tests/gpu-view/Support/GPUViewTestSupport/MutationPixels.swift) | Scrolling through both clip edges under glass and editing visible text gives the pixels, texture references and backdrop dependencies of a cold scene at each offset, on Vulkan and Metal |

#### Output demand

An output that shows nothing new does no work. The two-output control
above steps it. For an application run
`collider test session-kms.linux-x86_64 --filter 'ApplicationSceneTests/mutationStaysOnOneOutput'`.
Twelve local edits leave the neighbor with zero repaint wakes,
presentations and unchanged frames in the `frames` query.

### Materials

Both composers blur what lies beneath a [material](rendering-architecture.md#backdrop-materials)
in the same [steps](../../frameworks/rendering/Sources/RenderModel/Planning/DualKawase.swift).
A [clear blur](../frameworks/ui/bitmeadow-ui-graphics-contract.md#procedural-paint-and-backdrop-sampling)
is a [Gaussian](../../frameworks/rendering/Sources/RenderModel/Planning/GaussianBlur.swift).
The [Kawase](../../frameworks/rendering/Tests/Support/FramePlanningTestSupport/KawaseReference.swift)
and [Gaussian](../../frameworks/rendering/Tests/Support/FramePlanningTestSupport/GaussianReference.swift)
references use double precision and share no shader code. A pixel may
differ by one code value for each step before it.

| Check | Requirement |
| --- | --- |
| [Vulkan and Graphite](../../desktop/compositor/Tests/CompositorRendererLinuxTests/MaterialPixelTests.swift) in `gpu-headless.linux-x86_64` | Materials lie within the bound in every case and at every native step. One flat color stays exactly that color. The grain belongs to the output's pixels. Rounded and fading materials differ by at most two between the renderers. A material gliding by quarter pixels changes at its rim alone and shows the same on its way back. Clear blurs lie within 1.7 code values on Vulkan and six on Graphite, on top of the bound beneath |
| [Metal](../../backends/metal/Tests/CompositionMetalTests/CompositionTests.swift) in `apple-gpu.CompositionMetalTests.macos-arm64` | The same cases, steps and bounds |
| [Mac window](../../platforms/macos/Tests/MacPresentationTests/NativeWindowTests.swift) in `apple-gpu.MacPresentationTests.macos-arm64` | A repaired window with glass over a painting and a shadow equals a newly opened one |
| [Native frames](../../desktop/compositor/Tests/CompositorRendererLinuxTests/FrameRendererTests.swift) and [random ones](../../desktop/compositor/Tests/CompositorRendererLinuxTests/RepairPixelTests.swift) | A repaired frame equals a whole redraw byte for byte, with nested and moving materials, clear blurs over them, the glass of a moving window and extended color |
| [Pyramid](../../frameworks/rendering/Tests/FramePlanningTests/DualKawaseTests.swift) and [Gaussian steps](../../frameworks/rendering/Tests/FramePlanningTests/GaussianBlurTests.swift) | Drawing a part gives the pixels of drawing everything. The strength stays the same across scales. Unrounded steps lie within 0.2 code values of the Gaussian up to a sigma of 64 pixels |

### Shadows

Both composers, and Graphite as their control, work a [shadow](rendering-architecture.md#shadows)
out pixel by pixel. The [reference](../../frameworks/rendering/Tests/Support/FramePlanningTestSupport/ShadowReference.swift)
shares no formula with the shaders.

| Check | Requirement |
| --- | --- |
| [Vulkan and Graphite](../../desktop/compositor/Tests/CompositorRendererLinuxTests/ShadowPixelTests.swift) in `gpu-headless.linux-x86_64` | White shadows over black lie within 0.75 code values of the unrounded reference, colored ones within 1.75 for each shadow. A repair gives exactly the pixels of the whole, wherever it cuts |
| [Metal](../../backends/metal/Tests/CompositionMetalTests/CompositionTests.swift) in `apple-gpu.CompositionMetalTests.macos-arm64` | The same bounds. Random shadows over random quads give the same pixels whole and in pieces |
| [Planner](../../frameworks/rendering/Tests/FramePlanningTests/PresentationWalkTests.swift) and [warm-up](../../desktop/compositor/Tests/CompositorRendererLinuxTests/NativeWindowTests.swift) | A transform scales offset, spread, corners and blur together. A resize moves the edges alone. A shadow with no blur is planned as a rounded rectangle. A first frame with a shadow waits for no pipeline |
| [Display writeback](../../desktop/compositor/Tests/CompositorRendererLinuxTests/VirtualDisplayTests.swift), `gpu-drm.linux-x86_64 --filter gpuDRM_aShadowFollows` | A shadow that moves, changes color or shrinks with its layer leaves no old pixels |

### Renderer lanes

| Check | Run | Must show |
| --- | --- | --- |
| Composition shaders | `collider generate composition-shaders` and `collider generate browser-composition-shaders` | The [Slang program](../../backends/vulkan/Shaders/composition.slang) serves the Vulkan [composer](../../backends/vulkan/Sources/CompositionVulkan/Composer.swift) and, compiled to WGSL, the browser's. Regenerate both after an edit |
| Frame attribution, [test](../../desktop/compositor/Tests/CompositorRendererLinuxTests/FrameControlTests.swift) | `collider test gpu-drm.linux-x86_64 --trace --filter gpuDRM_frameControls` on virtual KMS, then the [frame inspector](../../tools/frame-inspector.sql) | One paint per frame, exact writeback RGB at four points, full output and then 1,024 pixels of damage. `bitmeadow_render_evidence` names the stage each input overloads: producer, GPU execution, client acquire or ready by target. A missing acquire timestamp or a large residual stays unresolved. Its durations say nothing of the desktop's cost |
| [Encoder comparison](../../desktop/compositor/Tests/CompositorRendererLinuxTests/CompositionEncoderTests.swift) with Graphite's [drawing of a plan](../../desktop/compositor/Tests/CompositorRendererLinuxTests/FramePlanRenderer.swift) | `gpu-headless.linux-x86_64` | Whole-pixel work within one level, or two where several layers round. Fractional, rounded and turned shapes no further from the sampled reference than Graphite. A repair in two pieces equals the whole frame inside and the earlier image outside, byte for byte. A repeated frame makes no pipeline, allocation or descriptor write. A refused frame leaves images, uploads and counts as they were |
| [Native frames](../../desktop/compositor/Tests/CompositorRendererLinuxTests/FrameRendererTests.swift) | `gpu-headless.linux-x86_64 --filter FrameRendererTests` | One submission per frame. Random edits, fractional scales, masks, pointers, refused frames and evicted images leave every display image and both copies byte-equal to a control that lowers the scene again and draws each operation whole. A retained stack is drawn once. A frame waits for its clients' acquires. A lost device fails the frame |
| [Lent buffers](../../desktop/compositor/Tests/CompositorRendererLinuxTests/NativeTargetTests.swift) | `gpu-drm.linux-x86_64 --filter NativeTargetTests` | The control's pixels through a second import, across a refused frame and buffers of another size, and the exact number of ownership transfers in every frame |
| [Painted frames](../../desktop/compositor/Tests/CompositorRendererLinuxTests/PaintedFrameTests.swift) | `gpu-headless.linux-x86_64` | Labels with a curve, text and a picture equal a control painter byte for byte. A large painting draws only the tiles that show, then only the one that changed. No image is drawn into while a held frame shows it. A painting the device refuses gets no frame and is drawn again |
| [Native windows](../../desktop/compositor/Tests/CompositorRendererLinuxTests/NativeWindowTests.swift) and [applications](../../integration-tests/window-client-conformance/Tests/LinuxHostIntegrationTests/LinuxHostPresentationTests.swift) | `gpu-drm.linux-x86_64 --filter 'NativeWindowTests\|LinuxHostPresentationTests'` | A window drawn into three GBM buffers in turn equals one drawn whole. Each frame is one submission that takes and gives back every buffer it samples. After a refusal, a failed context or a lost device, a later frame equals that of a window that lost nothing. Display P3, gamma 2.2 and gamma 2.8 change the pixels and compile nothing. A window at rest equals one drawn there from the start |
| [Scanout repair](../../desktop/compositor/Tests/CompositorRendererLinuxTests/ScanoutBufferTests.swift) and its [history](../../desktop/compositor/Tests/CompositorRendererLinuxTests/FinalPassTests.swift) | `gpu-drm.linux-x86_64`, `gpu-headless.linux-x86_64` | A rewrapped image repaired since its own last draw equals a full draw, across skipped slots, abandoned recordings, pipeline changes and full invalidation |
| Ready images on Metal, [suite](../../backends/metal/Tests/CompositionMetalTests/CompositionTests.swift) and [encoder](../../backends/metal/Sources/CompositionMetal/Composer.swift) | `collider test apple-gpu.CompositionMetalTests.macos-arm64` | Partial repairs match the whole redraw inside and keep marker pixels elsewhere. Rounded masks, batches and large quads match exactly however they are cut, in 32 random arrangements too. All six output encodings lie within two code values of the scalar reference. A refused conversion changes neither image. Seven queued frames keep their own records. A declined drawable stays usable |
| Painted frames on Metal, [painting](../../backends/metal/Tests/RendererMetalTests/MetalPaintingTests.swift) and [external images](../../backends/metal/Tests/RendererMetalTests/MetalExternalImageTests.swift) | `collider test apple-gpu.RendererMetalTests.macos-arm64` | Painted layers equal a new renderer's whole frames within two code values. An edited label leaves its neighbor and moves without another Graphite submission. A retained stack is read and not rewritten. Queued edits each reach their own target. A refused recording repaints on retry. A replaced import stays held until its producer's gate opens. Finish pipeline warmup before holding the queue |
| Mac windows on Metal, [pixels](../../platforms/macos/Tests/MacPresentationTests/NativeWindowTests.swift) through the production [services](../../platforms/apple/Sources/ApplePresentation/AppleApplicationServices.swift) and [tick gate](../../platforms/apple/Sources/ApplePresentation/AppleOutput.swift) | `collider test apple-gpu.MacPresentationTests.macos-arm64` | A first and a repaired frame equal a newly opened window exactly. The window admits each frame once and serials run without a gap. A resize during recording spends no serial. Late completions finish at the sizes they were drawn for. Detaching does not wait. A failed frame is drawn again through a replacement renderer, by the frame's [outcome](../../frameworks/rendering/Sources/BitmeadowRendering/OutputRenderOutcome.swift). A color beyond sRGB moves the window to half-float drawables |
| Clients' colors against the [reference](../../frameworks/rendering/Tests/Support/FramePlanningTestSupport/ColorReference.swift) | `NativeWindowTests` in `gpu-drm.linux-x86_64`, `MetalExternalImageTests` in `apple-gpu.RendererMetalTests.macos-arm64` | Eight colors at eight alphas differ by at most two steps of 255 under every alpha mode and declared space, enlarged, shrunk and declared anew without another buffer. A declared ICC profile looks as the space it describes |
| Clients' video | `gpuDRM_aClientsVideoLooksAsItDeclares` in `gpu-drm.linux-x86_64` | NV12 and P010 under every matrix, range and chroma location, and PQ and HLG over BT.2020, lie within two steps of 255. Each declaration changes some pixel. Three further frames of one encoding make no pipeline and write no descriptor |
| Gain map | `gpuDRM_aGainMapIsAsBrightAsTheDisplayCanShow`, and `aGainMapIsAsBrightAsTheDisplayCanShow` in `apple-gpu.RendererMetalTests.macos-arm64` | With headroom one, two, eight and one again, the brighter half gets as much more light as the headroom allows, within two steps of 255, without painting anew |
| Window copies against the [reference](../../frameworks/rendering/Tests/Support/FramePlanningTestSupport/CopyReference.swift) | `gpuDRM_whatIsTakenOfAWindowLooksAsItDoes`, and `whatIsTakenLooksAsTheOutputDoes` in `apple-gpu.RendererMetalTests.macos-arm64` | Copies of a frame, whole, enlarged and shrunk, match what the window shows for an sRGB client and a PQ client brighter than white. A snapshot looks as its client did and keeps what is brighter than white |
| Compositor outputs | `ScanoutRendererTests`, `RendererRecoveryTests`, `PreparedFrameTests`, `RoomTests` and `DRMReleaseTests` in `gpu-drm.linux-x86_64` | Correct frames with two outputs of which one is slow, refuses or leaves, a client buffer on a plane, a lock during preparation, rotating and evicted buffers, and a context or device lost three times. A display on another GPU reads every frame from the linear buffers it read before the loss. Teardown succeeds from every stage |
| Launch and packaging | Launch an external Swift application from a clean environment without the source checkout | A supported device has one complete drawing path and no other graphics API's dependencies. A missing loader or driver is reported by a process that starts. An unsuitable device fails with the unmet requirement named. Cancellation, surface replacement and device loss leave no stale callbacks. Check the [Collider reuse matrix](../collider/collider-build-qualification.md#graphics-configuration-changes) |
| Browser, [rendering](../../integration-tests/rendering/Web) and [GPU view](../../integration-tests/gpu-view/Web) checks | `collider test rendering.web.linux-x86_64 gpu-view.web.linux-x86_64` on a machine with hardware WebGPU | Headless Chrome changes shapes, opacity, shadows, clear blurs, glass, pictures, text, scrolling, the window's size and an animation. After each change the device is taken away and the scene drawn from nothing. The two canvases are equal, except that at most eight pixels may be one level apart. Edges of shadows and clear blurs follow the Gaussian's integral within three levels. A turn that changes nothing asks for no canvas texture. Every shader a view can reach has drawn. A view shows smaller than it was drawn. The [pool check](../../frameworks/rendering/Tests/FrameExecutionTests/ImageStorageTests.swift) covers reuse within a size |

### Paired painting and repair

Two tests in `gpu-headless.linux-x86_64` reach the same pixels two ways.
[Painting](../../desktop/compositor/Tests/CompositorRendererLinuxTests/DirectPaintingPixelTests.swift)
draws the same tiles in place and through textures at scales 1 and 1.25,
within 16 levels where two edges meet, on fewer than 100 pixels, and two
elsewhere. [Repair](../../desktop/compositor/Tests/CompositorRendererLinuxTests/RepairPixelTests.swift)
edits a scene at random for 18 seeds and holds every image and copy,
byte for byte, to a [redraw](../../desktop/compositor/Tests/CompositorRendererLinuxTests/NativeFrames.swift)
that culls, cuts and keeps nothing.

### Native Android applications

Run `collider test android-emulator.linux-x86_64 android-emulator-validation.linux-x86_64`.
The [emulator lane](../platforms/android/android-swift-java-qualification.md#phase-3--qualify-on-device)
launches each qualification application twice and requires the whole
lifecycle. Each settled scene repeats its [first picture](../../collider/internal/androidsmoke/pictures.go)
exactly. The validation lane requires no error of Cape Solis. The guest
draws on the host's GPU, so this says nothing of a phone's speed.

### RenderDoc captures

Unpack the [Linux distribution](https://renderdoc.org/builds) and set
`RENDERDOC` to its root. Keep the test's readback as the reference.

```sh
collider test gpu-headless.linux-x86_64 --renderdoc "$RENDERDOC" --filter 'gpuHeadless_nativeComposition|gpuHeadless_aRetainedStackShows|gpuHeadless_aRepeatedFrame|gpuHeadless_aChangingPainting'
collider test gpu-drm.linux-x86_64 --renderdoc "$RENDERDOC" --filter 'gpuDRM_buffersKeepTheirPixels|gpuDRM_aBufferWithoutAlphaCoversWhatIsBehindIt'
python3 tools/renderdoc-report.py "$CAPTURES" --passes --bindings --history
```

Each invocation prints a fresh directory below `.bitmeadow/renderdoc`, and
a filter that records nothing fails. The [report](../../tools/renderdoc-report.py)
checks each replay against the pixels the test read. `--passes` requires
one label around each pass. `--bindings` fails a draw that samples its
own color attachment. `--history` finds writes that leave the same bytes
behind. For Nsight Graphics put `ngfx-capture` on `PATH` and add
`--nsight <name>` to one case per invocation. A capture ends with the
submissions that read its pixels back. Leave those out of its cost.

### Recorded commands

The report holds each native submission in those captures to the
composer's own counts of passes, loads, draws, binds, barriers,
transitions, ownership transfers and uploads. It requires one submission
for the frame and no write outside the planned region. Only a painted
frame may have one submission before its own. RenderDoc 1.47 on the RTX
4090 replayed 56 encoder pairs and eight native frames on December 28,
2026, and all agreed. Graphite clears eight repair rectangles in one
draw. Use that as the batching control.

### Closing snapshot command replay

The [departure fixture](../../desktop/compositor/Tests/CompositorRendererLinuxTests/DeparturePixelTests.swift)
steps a close beneath a foreground with a clear blur and compares each
repaired frame with a full redraw. Run
`collider test gpu-headless.linux-x86_64 --filter gpuHeadless_departureMatchesFullRedraw`.
On the display run `collider test session-seat.linux-x86_64 --filter fullOutputDepartureAfterIdle`,
which closes a dark 3840×2160 window six times, each after 8 s idle.
Add `--trace --trace-passes` for pass times. Check `direct`, `covered`
and `receipt_only` first: a receipt has no image timestamp.

### Execution and effect checks

Exercise the [shared graph](rendering-architecture.md#scene-and-execution-graph)
on Vulkan and Metal. Keep expected values independent of the planner.
Inject loss before recording, between submissions and after commit.

| Case | Required comparison |
| --- | --- |
| Repair | Replay into three rotating, differently initialized images. Compare with a full redraw for fractional movement, reversal, partial clips, source reuse, rejected frames, lost contents and nested reads. Preserve bytes outside the repair |
| Lifetime | Hold an acquire, reject after preparation, fail between submissions, replace the device and deliver stale completions. Require balanced uses and no premature scratch alias |
| Retention | Compare cold build, hit, partial validity, second display, forced eviction and rebuild. Hold previous readers, replace content under the same handle and change lock domain. Check peak resident, transient and pending bytes against policy |
| Effects | Compare shadows and glass with the references above, each intermediate included. Translate glass over a static pattern in fractional steps, reverse it and cross backing scales. Check seams during animated resize, halo continuity and stable noise |
| Output | Verify first and last use, conversion, pointer inclusion, capture exclusion, direct presentation, SDR and HDR with the same logical inputs. Confirm actual submissions, barriers and waits in a capture |
| Production workloads | Plane-only frames draw nothing. Window turnover retires storage by idle. Drag, fractional scale and three rotating targets keep edges, order and per-target repair. Padded SHM, DMA-BUF and external textures keep channels, acquire before use and release after the last reader. Output color follows the [color contract](../architecture/bitmeadow-runtime-architecture.md#output-color). Captures carry no stale pixels. Mixed refresh, hot unplug and device loss progress independently and retire once. Report untested combinations |

### Physical display lanes

| Check | Run | Conditions and evidence |
| --- | --- | --- |
| [Application scenes](../../integration-tests/session/Tests/SessionIntegrationTests/ApplicationSceneTests.swift), Linux | `collider test session-seat.linux-x86_64 --interrupt-desktop --trace --trace-gpu-state --filter ApplicationSceneTests` | One window fills the display for 250 steps. Require the step marker before motion and at rest and at least 98 presentations per 100 steps. Match submissions to completions by process, context and serial. Read `swift.renderer.frame.record_total_ns` and the `conversion`, `direct` and `copies` counters |
| Pass breakdown | Add `--trace-passes --filter 'ApplicationSceneTests/(labelsChange\|chartsChange)'` | A separate run, since the timestamps change the commands. Match `renderer.vulkan.pass` and `renderer.vulkan.handoff` to a submission and check the pass count on every frame |
| [Application scenes](../../integration-tests/mac-host/Tests/MacHostIntegrationTests/ApplicationSceneTests.swift), Mac | `xcrun xctrace record --template "Metal System Trace" --all-processes --time-limit 15s --no-prompt --output scene.trace`, then `collider test mac-display.macos-arm64 --interrupt-desktop --filter ApplicationSceneTests/labelsChange` | One scene per trace. The lane runs only when named and confirmed. The app is frontmost, covers the display and takes every step. Take GPU time from `metal-gpu-intervals` for the `Scene` record's PID and interval, merging overlapping work |
| First frames | `dragsAfterIdle` and `residentDragAlongTitleBar` in `session-seat.linux-x86_64`, with `--trace --trace-stacks` to attribute a commit | Press and drag after 1.5, 5, 12 and 30 s without input. Use the static shell and check for intervening commits in every long pause |
| Pointer | `motionShowsInOrderWhileTheOutputShows` and `isolatedCursorFeedback` in `session-seat.linux-x86_64` | A thousand moves a second over idle, composed, loaded and recorded content. Cursor-only feedback dates receipt on the NVIDIA path |
| Commit phases | `collider test session-seat.linux-x86_64 --trace --filter commitPhasesOnTheOwnDisplay` | 1,000 commits each of a whole 4K SHM image, 64 changed rows and a GPU-drawn DMA-BUF. Sample clocks and link generation every 250 ms and group frames by the nearest sample |
| Held markers | `heldMarkersMatchDisplayChecksums` in `session-seat.linux-x86_64` | Match each marker to one submission and reject intervening presentations, because the checksum query updates the head |

### Physical refresh comparison

The [display timeline](rendering-architecture.md#one-display-timeline)
needs separate measurements of the timing source and the scheduler.
Check the plumbing on virtual KMS first and group `bitmeadow_refresh` by
phase source, timing, evidence and terminal. On the physical display
keep kernel, driver, vblank setting, mode, refresh policy, devices,
clocks and load the same across a pair. Separate the first three
completions from sustained updates, cursor-only movement from direct
scanout and composition, and fixed refresh from VRR. For NVIDIA follow
[display driver admission](../desktop/compositor/compositor-hardware-qualification.md#display-driver-admission)
and compare the [patched pair](../desktop/compositor/compositor-hardware-qualification.md#clock-and-boot-verification)
with matching stock. Report prediction coverage, error against an
independent reference, readiness misses and confirmed missed refreshes
separately. Without a reference leave visible timing unknown.

## Current results

Each table names its host, date and build. None sets a regression limit.

### Applications on the RTX 4090

RTX 4090, driver 620.85.02, 3840×2160 at 120 Hz with VRR and direct
scanout, automatic clocks, no browser, December 28, 2026. One traced
build held both renderers. Medians per step over two runs of 250 steps,
Graphite / native. Cycles are GPU time times the sampled graphics clock.
Part of Graphite's glass ran at 2535 MHz, which its elapsed time shows.
The table's presentations came 21.21 ms apart at the median: renderer
savings alone do not make presentation smooth. These figures predate
direct glyph composition, which the [layout qualification](../frameworks/ui/native-layout-qualification.md)
measures.

| Scene | Thousand cycles | GPU µs | CPU recording µs |
| --- | ---: | ---: | ---: |
| One card moves | 19.7 / 14.4 | 58.9 / 40.1 | 315 / 211 |
| Everything moves | 260.8 / 216.7 | 901.9 / 686.0 | 926 / 619 |
| Shadows resize | 134.5 / 92.5 | 350.0 / 288.2 | 484 / 352 |
| Glass moves | 306.8 / 189.8 | 208.1 / 403.1 | 1,030 / 612 |
| Text changes over glass | 19.8 / 16.8 | 52.6 / 51.0 | 312 / 337 |
| A card moves beneath glass | 251.7 / 155.4 | 647.0 / 475.8 | 783 / 425 |
| Eight labels change | 18.9 / 20.9 | 56.6 / 57.7 | 413 / 420 |
| Charts change | 187.6 / 156.4 | 537.1 / 449.4 | 457 / 491 |
| A table of 1,920 labels changes | 170.5 / 127.8 | 775.6 / 579.9 | 6,617 / 5,664 |

### Applications on a Mac's display

M2 Ultra, macOS 27.3, 5120×2880 at 120 Hz on an external display,
system clocks, load average about 2, December 28, 2026. One traced build
held both renderers. Means per step of two runs, Graphite / native. The
clocks move a rendering thread's time threefold between runs, so compare
instructions. The native table spent 66% of its rendering thread
planning the frame and 28% recording it.

| Scene | GPU µs | Rendering thread µs | Million instructions |
| --- | ---: | ---: | ---: |
| One card moves | 210 / 191 | 4,739 / 4,935 | 15.4 / 15.0 |
| Everything moves | 285 / 293 | 4,919 / 5,034 | 21.2 / 23.7 |
| Shadows resize | 321 / 306 | 4,730 / 4,897 | 20.2 / 19.9 |
| Glass moves | 536 / 507 | 4,173 / 4,285 | 33.1 / 31.3 |
| Text changes over glass | 194 / 179 | 4,577 / 4,742 | 19.0 / 20.1 |
| A card moves beneath glass | 588 / 525 | 4,243 / 4,315 | 33.1 / 30.6 |
| Eight labels change | 217 / 176 | 4,667 / 4,772 | 19.1 / 20.8 |
| Charts change | 248 / 239 | 4,478 / 4,401 | 17.6 / 23.0 |
| A table of 1,920 labels changes | 91 / 114 | 17,015 / 18,336 | 301.3 / 329.4 |

### Desktop window drags

RTX 4090, driver 620.85.02, 3840×2160 at 120 Hz, automatic clocks,
8-bit composition, no browser, December 28, 2026. One tree, one run per
renderer, passes timed. Means per frame, Graphite / native.

| Drag | Thousand cycles | Clocks, MHz | Recording µs |
| --- | ---: | ---: | ---: |
| 480×300 over the desktop, after idle | 86 / 56 | 210 | 376 / 197 |
| The same, back | 30 / 26 | 210 | 318 / 219 |
| 480×300 over a panel, new pixels | 171 / 102 | 2535 | 383 / 185 |
| 1600×1000 over a panel, new pixels | 158 / 126 | 210–345 | 432 / 243 |
| 1600×1000 over a panel, held pixels | 86 / 81 | 210 | 411 / 205 |
| 1600×1000 over two windows, new pixels | 345 / 209 | 2535 | 469 / 258 |
| 1600×1000 over two windows, held pixels | 94 / 87 | 270–465 | 384 / 203 |

### Sustained full-image commits on automatic clocks

RTX 4090, native AB30 scanout at fixed 3840×2160 and 120 Hz, driver
620.73.04, 16-lane link, December 20, 2026, traced. Frames at 405 MHz
memory and link generation 1, medians in ms, unkeyed / keyed sessions.

| Client | Frames | Missed | Transfer | Graphite GPU | Start to ready | Commit to flip |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Whole image | 794 / 778 | 794 / 778 | 10.10 / 10.10 | 3.96 / 3.94 | 15.04 / 15.08 | 21.76 / 21.72 |
| 64 rows | 620 / 530 | 0 / 0 | 0.31 / 0.31 | 0.13 / 0.13 | 1.42 / 1.42 | 6.13 / 6.10 |
| GPU image | 426 / 438 | 0 / 0 | none | 4.20 / 4.20 | 5.16 / 5.12 | 11.31 / 10.93 |

The driver lowers its clocks while the client keeps committing. The
33,177,600-byte transfer takes 1.52 ms at 10501 MHz and generation 4,
5.09 ms at 810 MHz and generation 2, and 10.10 ms at the lowest state,
about 82% of each link's nominal rate. On December 24 the sweep stayed
at 10251 MHz with Chrome and Blender on the GPU: 6,452 of 6,453 frames
cost under 4 ms and none of them missed.

### First frames and pointer motion on one timeline

RTX 4090, fixed 3840×2160 at 120 Hz, driver 620.85.02, automatic
clocks, December 28 and 29, 2026. The cursor goes with the frame.

| Measure | Result |
| --- | --- |
| First frame of a drag, asked to shown | 4.5–11.0 ms with no cursor commit ahead of it, where it took 13.4–24.5 ms behind one to three |
| First commit after 5 and 12 s idle, static shell | 0.246 and 0.331 ms, where it slept 8.237 and 7.087 ms behind vblank registration |
| Pointer report to flip, p50 / p95 / p99 / max in ms | Plane alone 4.3 / 8.0 / 8.3 / 8.6. Continuous composition 5.1 / 8.8 / 9.1 / 9.4. Loaded GPU 5.2 / 8.8 / 9.2 / 9.5. Recording 5.2 / 8.8 / 9.2 / 9.5. A move alone reports its receipt on this driver, about 1 ms ahead of the refresh that shows it |

### Other figures

| Topic | Host, date, build | Figures |
| --- | --- | --- |
| Cold start and memory | The drag sessions above | With no stored pipelines the first frame records in 265–279 ms against 199–241 with Graphite. Kept images peak at 77–112 MB against 79–114 |
| Browser samples, previous renderer / WebGPU composer | Chrome 159 with Vulkan ANGLE on the RTX 4090's display, 3840×2160 at 120 Hz, load average about 8, December 28, 2026, one run each | Page ms and thousand GPU cycles: Pelagia 2.7 / 3.8 and 858 / 1,062, UI Basics 0.9 / 0.5 and 250 / 248, Landscape 1.1 / 0.8 and 1,630 / 1,541, Cape Solis 1.5 / 0.5 and 509 / 362. Landscape rose from 81 to 120 frames per second. In headless Chrome at 3840×2160 Pelagia in large tiles takes 296 MiB of textures |
| SHM uploads, Graphite upload → shared texture | RTX 4090 rendering for a virtual display, one 3840×2160 client, alternating whole runs, undated | Complete image and 64 rows: main-actor composition 2.54 → 0.58 and 2.39 → 0.50 ms, frame start to rendered 5.94 → 3.99 and 5.87 → 2.23 ms, capture 14.8 → 7.1 and 15.3 → 7.1 ms, commit to presented after a key 19.4 → 16.1 and 17.4 → 12.8 ms |
| Full-output close in the idle state | RTX 4090, fixed 4K at 120 Hz, December 26, 2026, passes timed | 448 composed frames over six closes. GPU p50 / p95 2.932 / 5.072 ms. First pass 4.101 ms in the first 50 ms and 2.102 ms after 320 ms. 21 frames ready after target |
| Resize and replacement after idle | RTX 4090, fixed 4K at 120 Hz, driver 620.73.04, December 20, 2026, traced | All eight resizes ready, last flip at 65.35 ms. Replacement first flips at 8.53 ms and 57 of 58 frames are ready. No interval over 12.5 ms |
| Completion handoff on the main thread | The same host, December 20, 2026, traced | Median 17.3 and 15.7 µs from kernel wake and at most 0.21 and 1.26 ms, against up to 8.18 ms through worker threads |
| Fixed-primary scheduling | RTX 4090 to a Dell S2725QC over HDMI, fixed 4K at 120 Hz, patched 620.85.02, December 26, 2026 | Scene latch to first active line 6.59 ms median and 7.98 ms p95. Three of 314 phased targets over half a refresh late. Composition 0.057 / 0.242 / 0.313 ms median, p95 and longest |
| Label frames | RTX 4090, 4K at 120 Hz with VRR, driver 620.85.02, traced with GPU state | All eight edits in one pass of 456×522 pixels. 95th percentiles: encoding 28 µs, submission 60 µs against Graphite's 94, recording 499 µs against 473 |
| Worker-owned staging | RTX 4090 workstation, real scheduler, before GPU submission | Six concurrent 4K clients deliver in 8.73 and 8.56 ms with three idle allocations per worker, against 10.34 and 10.82 ms with migration. Changed rows deliver in 0.70 and 0.57 ms |
| Reading a 4K snapshot | SHM probe, 33,177,600 bytes, median / p99 | Positional read 4.01 / 4.51 ms, mapped bulk copy 1.55 / 1.87 ms, mapped rows 2.61 / 3.10 ms |

## Rules learned

| Area | Rule | Reason |
| --- | --- | --- |
| Measurement | Record the scene, operation, expected bottleneck, primary metric, required gain, memory ceiling and pixel error before the first candidate run. Start once the same-build control is stable | The control sets the noise allowance a gain must exceed |
| Measurement | Change one thing at a time: the plan under the existing encoder, then one operation under a fixed plan, then each backend's best legal plan | This separates work selection from how an operation is drawn. A stall both encoders share gives no reason to switch |
| Measurement | Compare at equal graphics clocks and compare elapsed GPU time too. Record the desktop's own GPU use and the PCIe link state | Other work on the GPU sets its state: a browser decoding video held 2535 MHz. An RTX 4070 Ti upload rose from 4.99 to 39.65 ms when its link fell to generation 1 |
| Measurement | Never sum overlapping intervals, infer queue delay by subtracting GPU time from fence latency, or infer a cause from a fence residual | GPU intervals overlap CPU work and dependent drawing |
| Measurement | Report misses against the chosen target and presentation within one refresh separately | Choosing a later target adds a refresh without a miss |
| Measurement | Compare clock states, never run totals | Startup clocks cover the first seconds, so the share of misses depends on how long the run lasts |
| Measurement | Judge deadlines with `--trace-stacks=false`, and repeat without capture tools for acceptance | The stack sampler stops the display thread for up to 12.35 ms |
| Measurement | Count ownership transfers | Pixels and validation passed with every transfer left out |
| Measurement | For a transition report the first two responses, readiness misses and intervals over 12.5 ms, in the first 300 ms and over the whole motion | A gain can move a stall to the next frame or into cleanup |
| Measurement | Keep timing thresholds out of pixel tests. Never average away a protected pixel, a missing element or an incorrect release | A single run on a shared desktop cannot set regression limits |
| Measurement | Fill test scenes with whole 8-bit levels | A color halfway between two rounds by where its draw is cut |
| Rendering | Damage adds the margins of antialiasing and filtering to what a view names | A moved shape left a faint edge behind |
| Rendering | Keep a clear blur's halo in [scene repair](../../frameworks/rendering/Sources/RenderModel/Planning/FrameDamage.swift). Present the edits, the outputs of all reached filters and cursor damage | The filter needs the right input, and a halo pixel that changed by itself must still reach the display |
| Rendering | Repair each rotating scanout image since [its own last valid contents](../../frameworks/rendering/Sources/FrameExecution/FinalPassHistory.swift), and whole on unknown history | Repairing only the latest frame's changes left 835–3,140 wrong bytes on every partial draw |
| Rendering | Sample the finished composition and a material's source in place. A material copies nothing | Full-image backdrop copies cost 7.17 ms of GPU time a resize at idle clocks where regional ones cost 0.72 ms |
| Rendering | Do not draw straight into the scanout image | It cost 6.57–9.84 ms at the 95th percentile against 5.35–6.12 ms, and the [composition](../../frameworks/rendering/Sources/FrameExecution/CompositionStore.swift) supplies cursor-free pixels for captures and backdrops |
| Rendering | A shadow has no image, and its middle is a plain fill | An image per shadow took up to 17.3 ms to allocate on a resize. A nine-slice was three code values off at quarter-pixel positions. Reading less of each shadow saved about 0.4 ms |
| Rendering | A mask or border costs only the pixels it reaches | The border shader ran for 1.6 million pixels inside a hairline frame, a quarter of the frame's time |
| Rendering | The planner knows every opaque interior. The wallpaper takes the screen's edges and the shell declares its opaque region | An unknown opaque background was filled twice, 6.6 million pixels. The final repair of a close fell from 7,967,916 to 407,040 pixels |
| Rendering | A quad that replaces what it covers keeps full precision | In half precision a repair rounded a color differently from a whole clear |
| Rendering | Match a blur's scratch image to each rounded size | Sampling normalizes by the image's dimensions. A larger reused image put 1,947 pixels one level off |
| Rendering | Pad a [page](../../frameworks/rendering/Sources/FrameExecution/PaintPages.swift) line by its height and grow pages geometrically | Rounding lines to eight pixels split eight label edits over two passes. Larger first pages raised GPU time from 64 to 73 µs |
| Rendering | Paint a window-sized painting in [large tiles](../../frameworks/rendering/Sources/RenderModel/Planning/PaintProduction.swift) | Small tiles draw long curves again in each one, and one image keeps four samples of color and depth at full size |
| Rendering | Publish paint cache entries as immutable image views | That removed every painting image copy |
| Rendering | Prepare a transfer curve's pipeline independently of its parameters | The first conversion then compiles nothing |
| Rendering | Reset a slot's command pool when its submission completes, never when the next recording begins | NVIDIA 620.85.02 waits in `vkBeginCommandBuffer` at low clocks. Encoding fell from 157 to 28 µs at the 95th percentile |
| Rendering | Retire client textures immediately. Reuse across surfaces waits for the last sampling submission and all transfer writers and needs a full upload | A fixed 100 ms delay shortened the worst gap and left fewer timely frames |
| Rendering | Sample a texture by the committed surface size, client margins included | A 960×600 buffer showed only within the former 480×300 extent |
| Scheduling | A thread that owns a deadline waits for its own events, with no dispatch source between. The [main run loop](../../platforms/linux/system/Sources/LinuxReactor/LinuxMainRunLoop.swift) waits on the ring's completion descriptor and the [display's thread](../architecture/bitmeadow-runtime-architecture.md#rendering-and-presentation) sleeps on the DRM device | A completion that crossed worker threads stalled about 8 ms on an efficiency core and cost a refresh |
| Scheduling | Keep the clock's window of 64 costs. A cost includes the successful commit attempt after readiness, and the [event tests](../../desktop/compositor/Tests/CompositorRendererLinuxTests/DrmEventsTests.swift) check that a display hold adds none. The lead is not capped at one refresh once four frames in a row cost more than one | No shorter memory predicts an isolated slow frame, and every estimator that flips earlier also misses more. Three direct frames ready 561–682 µs early were accepted too late. An overrun must aim at a refresh it can reach |
| Scheduling | The cursor goes with the frame on one timeline | Cursor-only commits each took a refresh, and the first frame waited behind them |
| Scheduling | A frame wanted only for a capture composes at once, at the output's pace while nothing changes | A capture fell from 16.7 to 7.1 ms |
| Scheduling | Do not add a CPU affinity policy from a pinned benchmark alone | Unpinned Wayland service turns had a p99 of 120 µs |
| Clocks | The compositor never raises clocks | The former lease helped only with 35 ms or more of notice and held the RTX 4070 Ti's memory clock at its floor, where light frames took twice the GPU time |
| Clocks | Treat the idle state as a cost a frame must fit: 210 MHz graphics, 405 MHz memory and link generation 1 on the RTX 4090 | A full-output close runs in it throughout at about 5.1 ms a frame. Delays on two beats 100.16 ms apart take a frame to 9.4–11.2 ms. Neither the trace's samplers nor the firmware's state monitor causes the beats |
| Clocks | Accept the whole 4K SHM image's slow transfer at the lowest clocks. Keep it as the failing control | The link is the limit, so another encoder cannot recover it. Changed rows and GPU-drawn images do not miss there |
| Clocks | Render only on the [GPU that drives the display](../desktop/compositor/compositor-hardware-qualification.md#gpu-placement) | A copy to another GPU's display crosses the PCIe link, about 5.6 ms a frame on the RTX 4070 Ti. Moving the monitor between GPUs supported no hardware conclusion |
| Uploads | Keep the complete, owned worker snapshot, read by an isolated [copier](../desktop/wayland/swift-wayland-architecture.md#shm-snapshot-ownership) with a persistent mapping | A borrowed pointer cannot survive until recording. The mapped read reached the earlier refresh in 448 of 500 4K commits |
| Uploads | Upload SHM through a texture the compositor fills outside Graphite: changed rows against the texture's accepted generation, every row on uncertain history, one transfer submission ahead of Graphite's frame, retired by its own fence | The copy leaves the main actor, and only changed rows transfer and redraw |
| Uploads | The serial ledger numbers Graphite's submissions only | A transfer numbered with its frame would release that frame's resources when the transfer finished |
| Uploads | Use worker-owned staging with three idle allocations per worker for the native path. Do not migrate mappings, wait for an owner or keep repair bases in staging | It removed migration and nearly all allocation. A lost repair costs a 7 ms read where a kept one costs about 1 ms. Continuous resizing is the one loss |
| Uploads | Reject host-pointer import and never probe it on a live renderer. Keep `udmabuf` deferred | A read-only mapping of a sealed snapshot failed to import and left ordinary allocations failing. `udmabuf` readbacks were inconsistent |
| Uploads | Prefer the last client of an idle worker and allow immediate spill | Alternating clients fell from 7.21 to 2.10 ms a snapshot |
| Uploads | Never rely on a drop packet for an exclusive handoff, and never dispatch another write until all readers retire | Eight new writes started before the old mapping was removed |
| Uploads | Free staging [between frames](../desktop/wayland/swift-wayland-architecture.md#returning-memory), off the actor, after checking all connections for an active read | Eviction took 8.79 ms on the actor, and a worker release beside an upload stretched the upload to 11.00 ms |
| Uploads | Swift encodes Vulkan commands directly | A temporary probe on the RTX 4090 with Swift `-O` and C `-Os` encoded 1,036 commands in 11.8–12.5 µs from Swift and 11.3–12.4 µs from C, about 12 ns a command in the driver |

### One start rule

The [clock](../../desktop/compositor/Sources/CompositorServer/PresentationClock.swift)
has one rule where it had five. A frame starts as far ahead of its
refresh as the slowest of the last 64 took, plus 1 ms. A frame asked
for later than that starts at once and aims at the first refresh it
makes if it takes as long as the last one, plus 1 ms. Replayed over
eight desktop sessions on the RTX 4090 at fixed 4K and 120 Hz, 14,199
frames, it was late 107 times against 127, at 8.19 ms from request to
shown at the median. It costs 0.15 ms on average.

### What the kernel dates

A completion's timestamp tells when the display refreshed, at the first
visible line. The event comes in the [blanking before that line](https://github.com/torvalds/linux/blob/v7.0/drivers/gpu/drm/drm_vblank.c),
so a genuine date can lie up to that long after its receipt. DRM's own
helpers, which amdgpu and vkms use, date a completion with the refresh
that shows the commit. The admitted NVIDIA driver completes a commit
0.13 ms after acceptance at the median and dates it with the refresh
before the one that shows it. On the RTX 4090 at fixed 4K and 120 Hz
the image observation followed the date by exactly one refresh in 4,443
of 4,451 frames. Kernel dates fit the period to about 7 µs. Network
time was adjusting `CLOCK_MONOTONIC` by 94 parts per million, so a
prediction from a date a second old is off by up to 94 µs. Bitmeadow
predicts for a second. A commit of the cursor plane alone is dated on
the same refreshes and takes no refresh from a frame. At variable
refresh a date tells nothing of the next refresh.

### NVIDIA display baseline

Research Candidates 1–21 ran on the RTX 4090 driving a Dell S2725QC
over HDMI at fixed 3840×2160 and 120 Hz, on the 620.85.02 open driver,
on December 25 and 26, 2026. Repeat the [image observation checks](../desktop/compositor/compositor-hardware-qualification.md#hardware-presentation-evidence)
after any driver, firmware, clock or mode change. The kernel probes were
temporary and stay in the [instrumented driver](https://github.com/bitmeadowhq/open-gpu-kernel-modules/tree/5d5c79932242ad72006c28b0984aacd0a51b950c/nucleus).

| Rule | Reason |
| --- | --- |
| Never infer image identity from a validated timestamp. Keep counts, clock validation and completion independent | On stock 620.73.04 with vblank off every completion carried software time and sequence zero. With it on, counts advanced regularly and every timestamp preceded acceptance. Of 334 replayed flips 24 matched a retrace before their own acceptance |
| Restart count validation across idle | A fresh timestamp survives the loss of count continuity. Eight gaps of 0.308–3.241 s advanced the sequence by one |
| Follow a notifier slot across an arm of the opposite one. Treat a new binding as provisional until its apply succeeds, and reject unchanged, unstable or sentinel words | The primary uses two alternating slots. Ending the comparison at the opposite arm lost 158 of 328 starts |
| Fit the GPU timer to raw CPU time per device and clock epoch, and project the raster trigger before adding the offset to the first active line. Leave a software completion usable when calibration fails | All 6,064 replayed raster callbacks tracked within an estimated 49,800 ns. Agreement checks the model, not its accuracy |
| A held checksum identifies content, not the instant of scanout | The query updates the head |
| Separate atomic completion, ordered feedback and storage release. A stationary image produces feedback without a successor | All 329 composed and 201 uncovered direct submissions matched their projections with feedback in order |
| Reserve one opportunity for the acknowledged primary on a fixed grid | Without it 219 of 311 targets missed by a refresh while the display kept scanning at 120 Hz |
| Keep deadlines in the GPU's clock domain and use the driver's current fit for admission | A hardware threshold held all 16 flips to their first eligible refresh within 1 µs. An estimate from elapsed monotonic time diverged by 54 µs in 933 ms. No safe latest submission time is established |
| Move the cursor independently only by position, with its image unchanged | All 12 such updates succeeded during a pending primary flip. All 36 with any other change returned `-EBUSY` |
| Keep cursor acknowledgments out of hardware latency | NVKMS allocates no cursor notifier, and a store does not date a latch. Predicting the refresh cut a 120-move burst from 120 commits to 54 |
| The driver orders an observed flip before the vblank registration it queues | Registration under the NVKMS lock blocked the first commit after idle for 7–8 ms |
| A successful fence deadline request establishes no driver action | NVIDIA's semaphore fences have no `set_deadline` |
| Close input descriptors through the [bounded queue](../desktop/desktop-handoff-qualification.md#input-acquisition) | A synchronous close took 13.676 ms and delayed feedback by a refresh |
| Rebuild plane color tables from current properties on attachment | A stale input table darkened the returning desktop |

### Windows runtime experiments

Linux x86_64 cross-compiles Windows x64 Swift and runs it under Proton.
Asynchronous Swift programs stalled there on a lock inversion in Wine
between the exiting primary thread and a starting worker. The
[scheduling controls](../../collider/internal/fixture/testdata/windows/README.md#scheduling-controls)
isolated it. The [Dispatch patch](../../collider/internal/windispatch/main.patch)
keeps the original thread in `dispatch_main` and drains the main queue
there. With both DLLs of the [Collider product](../collider/collider-build-qualification.md#windows-dispatch-product)
both desktop controls completed three runs each. Destroying a shared
semaphore per window size stalled intermittently in Wine. An
application's device therefore shares one timeline for as long as it
lives, and a window imports it once. That passed 12 launches in a row.

### Adoption record

Keep a decision per operation and backend. Require a primary gain beyond
measured noise on the integrated workload and every existing regression
gate. Reject added host round trips, full-image copies and blocking
waits. Require one composition submission when producers are ready.
Repeat the checks on changes to a shader compiler, Skia milestone,
synchronization contract or supported device capability. No renderer
composes with Graphite. Tests keep its drawing of a plan as a control.
All four composers were adopted on December 28, 2026.

#### Vulkan composition on the desktop

The Vulkan composer draws every frame, copy and capture of the
compositor. Graphite paints text and what the composer does not draw in
place, in a submission of its own. A frame of ready content is one
submission and waits for nothing on the CPU. The [drags](#desktop-window-drags)
took fewer cycles and about half the recording time in every case.

#### Vulkan composition of applications

Linux, Android and Windows hosts make the composer with every device and
offer no other. In the nine [scenes](#applications-on-the-rtx-4090)
native took 15–38% fewer GPU cycles in eight and 11% more where eight
short labels change, which are painted into a page first. Reopen if an
application that mostly edits small text nears its budget.

#### Metal composition of applications

A Mac's host makes the Metal composer for every graphics context and
offers no other. It requires Metal 4. In the nine [scenes](#applications-on-a-macs-display)
native took 4–19% less GPU time in seven, 3% more where everything
moves and 25% more for the table, which paints labels into pages.

#### WebGPU composition in the browser

A page plans, keeps and repairs its frames as every other host does, and
its [composer](../../backends/webgpu/Sources/CompositionWebGPU/Composer.swift)
draws them with the browser's WebGPU. Graphite paints into images on the
same device, in a submission before the composer's. For a renderer
change run the browser row of the [renderer lanes](#renderer-lanes) and
compare all six [samples](https://github.com/bitmeadowhq/samples).

## Open and unmeasured

Performance work resumes after an independent application built on the
published SDK supplies real workloads. Until then these stay open.

| Area | Never measured or still open |
| --- | --- |
| Hardware | Integrated GPUs, AMD and Intel drivers, a phone's speed (on a Pixel 7 Pro with Android 17 and a Mali-G710 both renderers passed and agreed within 2 of 255), Apple silicon other than an M2 Ultra, a real Windows PC and browsers other than Chrome |
| Energy and idle | Power under a sustained client, idle board power and wakeups, operating system thread wakeups on a quiet output, a laptop's power, and any energy comparison of clock policies |
| Memory bandwidth | No run measured memory traffic or cache misses. Hardware cache counters were unavailable |
| Latency | Input to photon, visible timing against an independent retrace reference, a cursor's latch time, and cursor motion over a directly scanned out client |
| Display paths | VRR timing, half-float compositions, HDR10 signaling, connector unplug, ten-bit equality of repaired scanout images, cancellation of a timed flip after acceptance, an independent cursor image swap, and video modifiers with other chroma filters or locations or with planes in separate memory |
| Clocks | Performance at sustained high clocks, the source of the 100.16 ms beats, and why drawing into the scanout image costs more |
| Uploads | Several busy clients, continuous resizing and scrolling, and worker-owned pools with row-only staging in production |
| Planning | The table's planning cost on both hosts. Measure a build [without library evolution](../collider/native-swift-deployment-plan.md#phase-1--qualify-the-compiler-on-the-full-graph) before changing the planner |
| Shading and startup | Why Graphite's last blur step takes 24 µs where the native one takes 66 µs on the M2 Ultra. Total cold-start cost, and the browser's pipelines, which compile with the first frame |
| Output demand | Minimum work under unresolved interruptions, moving links, multiple hosts, rotation and resizing motion |
| Mac and Windows | On a Mac, live resize and movement between displays, a failure from the driver itself and a painting the GPU stops while a frame waits. On Windows, native thread teardown and suspend, and the cause of Wine's wait while destroying a semaphore |
| Unexplained | Rare 1.2 ms `vkQueueSubmit2` calls on both renderers, a processor that is assigned but barely executes on efficiency cores, a GTK page that once did not glide after a flick, and about one session in a hundred that ignores its stop for 20 s in the supervisor |
