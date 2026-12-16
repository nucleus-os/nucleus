# Web platform qualification

Use this record for the [Web plan](nucleus-web-platform-plan.md). Recheck
the sources on toolchain, ABI, bridge, browser, GPU or Skia changes. Keep
observations separate from acceptance. Full Swift controls, portable
frame preparation and the GPU-disabled recording host passed in Chromium.
Production services, WebGPU drawing and display timing remain unqualified.

## Browser runtime

Compare each full Swift consumer in pinned headless Chromium with its
native executable. Record the SDK, compiler, browser, loader, actual
imports and exports, memory and output. Run offline with a fresh profile,
unshared memory and GPU access disabled. Fail on a trap, an unexpected
import, an incomplete run or any output difference. Rebuild the comparison
alone when the browser or loader changes. Keep the runtime adapter separate
from application bindings. Exercise application launch and callback
lifetime separately in Web Phase 3.

Portable Swift imports the math overlay as `WasmLibc`. The
[diagnostic compiler invocation](../../../collider/internal/wasm/command.go)
selects `WasmLibc=WASILibc`. Use `WasmLibc=EmscriptenLibc` for the
Emscripten trial. This selects math declarations at compile time.
Inspect the linked runtime imports separately.

`collider test 'wasm-*'` executed all ten comparisons with Swift 6.4.3
and Chrome Headless Shell 159.0.8154.59. The eight Phase 1 consumers,
the [frame consumer](../../../integration-tests/wasm-frame/main.swift)
and the [returning application](#returning-application) matched Linux output. The [frame comparison](#portable-frame-preparation)
uses the same 14 runtime imports as Foundation. Capturing actor state in animation predicates
had pulled in executor checks and additional clock and polling imports.
Value captures and ordered completion collection removed those imports.
The same check caught the row-count reduction in
[ClientUpload](../../../frameworks/rendering/Sources/NucleusRendering/ClientUpload.swift).
Swift 6.4.3 emitted a MainActor executor reference in `transferBytes`.
The release concurrency archive then required clock and polling imports
and its Clock object failed to link against Emscripten. Internalizing
the modules at link time retained that dependency. Sum the row ranges
directly and keep the portable frame import check unchanged.

The [runner](../../../collider/internal/wasm/check/browser.go) uses a
private Bubblewrap sandbox because nested Chromium namespaces failed on
the Linux role. It mounts the pinned browser, system libraries, fonts
and generated page read-only and writes the profile to temporary memory.
Only the [comparison loader](../../../platforms/web/qualification/consumer.js)
implements the SDK calls for this workload. It exposes no filesystem
or environment and forwards random bytes from the browser.

On Swift SDK or linker changes, inspect the linked import section again.
Trial removal of runtime dependencies with the same full Swift consumers.
Accept removal when every module instantiates with zero WASI imports and
no substitute WASI implementation, preserves diagnostics, hash seeding,
cancellation, ownership and task progress, and matches native results in
Chromium. Compare compressed size, startup, memory and frame costs before
adopting a different runtime. Keep the toolchain investigation independent
of the WebGPU drawing trials.

## Portable frame preparation

Run `collider test wasm-frame.linux-x86_64` and export the
`test.wasm-frame.linux-x86_64:record` output. The [fixture](../../../integration-tests/wasm-frame/main.swift)
links the production planner and rendering contracts with recorded text
metrics. It needs no platform font service or device. Loading the entire
text service pulled in the actor executor through isolated cleanup.
Keeping line geometry and glyph positions separate preserved native
cleanup and the runtime import boundary.

Swift 6.4.3 and Chromium 159.0.8154.59 matched the Linux reference.
The reactor exported memory, `_initialize`, `submitFrame` and
`completeFrame` with 22 initial pages. Check the following workload
again when selecting a drawing backend.

- Reject invalid spans, strides, alignments and overflowing offsets.
  Normalize BGRA with alpha and verify the default output encoding and
  sRGB transfer. Evaluate opacity halfway through a linear animation.
- Append each root with the production `UInt32.max` sentinel. Direct
  conversion to `Int` trapped in Chromium and passed on 64-bit Linux.
  Clamp to the target integer range before bounding by collection size.
  Project at scale two. Layers 1 and 3 sample
  surface 7 with visible widths 16 and 8. Layer 2 uses paint 7 between
  them. Exclude the offscreen surface. Redraw all 50 by 20 pixels on
  the next identical revision when the target preserves nothing.
- Produce a 16 by 12 extended-range image. Use the same image for
  source and destination-in coverage, multiply a rectangle over it
  and draw recorded text with source-over at glyph origins (2, 10)
  and (11, 10). The text and image handles share a number.
- Fail acquisition before submission. Fill the only slot, replace its
  target, then retire the discarded submission after returning to the
  browser. An early completion releases nothing. The matching completion
  releases surface 7 once across both appearances, even on a duplicate
  callback. No physical display time is available.

This compares semantic results and lifetime. The drawing trial must
also compare pixels, GPU completion, resource pressure and device loss.

## Swift and Collider

The Phase 1 standalone measurements below are historical controls.
Use the browser runtime above for current portability evidence.

The [Swift 6.4.3 SDK instructions](https://www.swift.org/documentation/articles/wasm-getting-started.html)
identify `swift-6.4.3-RELEASE_wasm`. Streaming the [published archive](https://download.swift.org/swift-6.4.3-release/wasm-sdk/swift-6.4.3-RELEASE/swift-6.4.3-RELEASE_wasm.artifactbundle.tar.gz)
through SHA-256 matched `5f24408dc9737ce4cb23b7e3ed4306cabfa02cc02f22ab260b14579b955d4b12`.
The full SDK includes `wasm32-unknown-wasip1`, Swift, Foundation,
Synchronization and a static concurrency runtime. The compiler reports
32-bit pointers. Module presence does not establish API completeness,
threading, executor progress, C++ compatibility or browser startup.
Use the matching full language toolchain for parity.

Run `collider build wasm.input` for the cross-build alone. Run
`collider test wasm-input.linux-x86_64` for the comparison. Capture the
binary, execution record and canonical inputs together with

```sh
collider build test.wasm-input.linux-x86_64 --results inputs.json \
  --output wasm.input:wasm=input.wasm \
  --output test.wasm-input.linux-x86_64:record=record.json
```

The Linux builder used [Swift 6.4.3 and its SDK](../../../collider/toolchain/toolchain-inputs.json),
Swift 6 mode, `-O`, static Swift libraries and wasm-ld with section
garbage collection. The SDK supplies the target Clang builtins as well
as Swift resources. The [consumer](../../../integration-tests/wasm-input/main.swift)
(Git blob `52af8ec3603e2c85fbee20dfbd44975e6679ed4c`) imported the separately
compiled NucleusInput module. Linux x86_64 and WasmKit printed identical
digit positions, unknown keys and UTF-8 payloads. The consumer checked
out-of-range digits at both integer extremes and rejected converting
`UInt32.max` to a signed 32-bit Int on Wasm.

The command exports `_start` and `memory`. One unshared 32-bit memory
starts at 20 pages with no declared maximum. The record lists target
features and all 14 `wasi_snapshot_preview1` function imports. The
[import check](../../../collider/internal/wasm/check/inspect.go) rejects
additional functions, foreign modules and imported memory. WasmKit ran
without directory grants even though the Swift runtime imports `path_open`.
Recheck each requirement before admitting another import. Qualify the
browser loader independently, including unresolved import diagnostics
and operation without general filesystem or socket access.

### Geometry comparison

Run `collider test wasm-geometry.linux-x86_64 wasm-input.linux-x86_64`.
Capture the same slots as above with `geometry` in place of `input`.
The [geometry client](../../../integration-tests/wasm-geometry/main.swift)
(Git blob `991b339ddcdcc97e1c8773c583d7296e20dee9b9`) passed against
NucleusGeometry on Linux and in WasmKit. The Swift SDK's WASILibc provides
sine and cosine. The rotation and composed transform agreed within
`1e-12`. The same signed rectangles, empty insets, nonfinite inputs and
half-open boundaries passed. An area of 8,589,934,590 square units
converted exactly to native Int and failed checked conversion to wasm32 Int.

The 7,195,989-byte Wasm command had SHA-256
`8560890d463b13852030fbc10b446c37dcbde56acb066ba9260f8439b52ac25b`.
It required the same imports, exports, features and memory limits as the
input command. Sharing the recipe changed the input task keys but preserved
the previous input binary byte for byte. A warm run reused both command
and comparison pairs and the four native products. Keep each fixture's
sources out of the other's keys.

### Time comparison

Run `collider test wasm-time.linux-x86_64`. The [time consumer](../../../integration-tests/wasm-time/main.swift)
(Git blob `246d191431b5e17f88fe3e65c8c926921f28fca1`) uses the same package
identity on both targets to exercise package-only arithmetic. Linux and
WasmKit agreed on fractional nanoseconds, half ties, invalid readings,
the last representable durations and overflow in both multiplication
and addition. A rounded Double representation of `UInt64.max` is already
out of range. Check the bound before converting.

The first Linux link exposed a dependency on libm from general floating
point rounding. Truncation and rounding a positive fractional remainder
of at least one half up need no such dependency. The 7,177,269-byte
command (SHA-256 `04d15c503f6d007a4cd9f30fbddb5724859bda7b3849114ef6cb9c6bd05311ac`)
had the same import, export, feature and memory record as geometry. It
does not request a host clock. The input and geometry binaries retained
their recorded digests.

### Paint payload comparison

Run `collider test wasm-paint.linux-x86_64`. The [paint consumer](../../../integration-tests/wasm-paint/main.swift)
imports NucleusGraphics. The original trial (Git blob
`7d63d6e26ed5b33f51e9d6465e16aabd02e37105`) used NucleusTypes
with its NucleusGeometry and NucleusInput dependencies. WASILibc
supplies the power function used by color conversion. Linux and WasmKit
decoded an extended-range color, path and scalar at a nonzero offset.
They rejected truncated ranges, impossible counts, unknown verbs and
paths consuming too many or too few points. A failed append left the
existing bytes intact.

Use synthetic headers to check sizes without allocating large buffers.
Both accepted 2,147,483,644 bytes. Only Linux accepted 2,147,483,648
and 4,294,967,292. Both rejected a length of 4,294,967,296. The
7,434,675-byte command (SHA-256 `bc72d3f11703629ab4e0d9d6b934395205263c6a3b90a7f823b58ac6e522d5b9`)
started at 21 pages with the same imports, exports and features as input.

### Synchronization and diagnostics

Run `collider test wasm-synchronization.linux-x86_64 wasm-diagnostics.linux-x86_64`.
On Linux and WasmKit the [lock consumer](../../../integration-tests/wasm-synchronization/main.swift)
rejected nested access without running its body, threw during the next
borrow and recovered the expected value. The [external logging client](../../../integration-tests/wasm-diagnostics/main.swift)
truncated a multibyte message at a scalar boundary, replaced its receiver
inside delivery, logged recursively and released the original capture
before the next call. Cancelling a stale registration preserved the new
one. A final call without a Wasm receiver produced no output. Keep native
descriptor redirection and contention tests alongside these comparisons.

### Resource disposal

Run `collider test wasm-resources.linux-x86_64`. The [resource client](../../../integration-tests/wasm-resources/main.swift)
used a counted handle with no descriptor, thread or external runtime.
Linux and WasmKit observed no owner after failed acquisition, zero
releases after transfer, one after explicit disposal and a second when
a later borrow threw. Check the counts before process exit.

### Headless Foundation

Run `collider test wasm-foundation.linux-x86_64` and
`collider test HeadlessFoundationTests` on each applicable native role.
The [external client](../../../integration-tests/public-source-contracts/Sources/FoundationClient/FoundationClient.swift)
imports only NucleusFoundation. It checks a rectangle inset and logs
through a bounded receiver before cancelling the registration. Linux
and WasmKit emitted the same line. The same client ran on macOS. The
Wasm command consumes separate client, Foundation, geometry, diagnostics
and synchronization objects, without a host, UI, graphics SDK or driver.
With Swift 6.4.3 the 7,207,397-byte command (SHA-256
`82a9a269a899b83d94f87f094330792e6d5b17a6afcb61ef550f8aacaca56281`)
started at 20 pages with no maximum. It retained the input client's
14 WASI imports and exported only memory and `_start`.

### Foundation witnesses

| Witness | Required trial |
| --- | --- |
| [OwnedHandle](../../../frameworks/foundation/Sources/ResourceOwnership/OwnedHandle.swift) | Check failed acquisition, transfer, cancellation and exactly-once disposal before the runtime exits. |
| [PhysicalKey](../../../frameworks/foundation/Sources/NucleusInput/PhysicalKey.swift) | Use the same source and data on native and Wasm. Check digit positions, unknown keys and text payloads without any native key table. |
| [Geometry](../../../frameworks/foundation/Sources/NucleusGeometry/Geometry.swift) | Check WASILibc rotation against native math, finite values, signed offsets, large extents, overflow and tolerances. |
| [Time](../../../frameworks/foundation/Sources/TimeConversion/Nanoseconds.swift) | Compare elapsed durations and finite second readings with explicit rounding. Keep origin selection and time acquisition in the caller. |
| [Paint payload](../../../frameworks/graphics/Sources/NucleusGraphics/PaintPayload.swift) | Reject unrepresentable counts, alignment overflow and out-of-bounds ranges before reserving storage or indexing bytes. |
| [Lock](../../../frameworks/foundation/Sources/NucleusSynchronization/Lock.swift) | Exercise single-owner access and nested callback attempts without pthread or blocking waits. Keep native contention and sanitizer tests. A no-op lock cannot prove isolation. |
| [Diagnostics](../../../frameworks/foundation/Sources/NucleusDiagnostics/NucleusLogger.swift) | Capture bounded records with a supplied sink and a missing sink. Keep descriptor writes and closing authority in their adapter. |
| [Application launch](../../../frameworks/application/Sources/NucleusApp/PlatformAppHost.swift) | Return from startup, drive callbacks, cancel pending work and detach. Check scene lifetime after `host.run()` returns and distinguish explicit teardown from process exit. |

## Build and reuse

At [`a52ee2a5`](https://github.com/nucleus-os/nucleus/actions/runs/49231934170)
a separate Linux checkout reproduced all 26 published outputs byte for
byte. Nine module tasks each produced a Swift module and object, and
eight commands linked the consumers. Repeat after publication with

```sh
collider build 'wasm.module.*' wasm.input wasm.geometry wasm.time wasm.paint \
  wasm.synchronization wasm.diagnostics wasm.resources wasm.foundation --reproduce
```

With separate Wasm module and object products, two local stores agreed
on keys and output digests for all twenty tasks in the four comparisons.
The warm repeat reused all twenty. Change the paint client alone to
exercise linking and execution while preserving the framework products.

At [`91c32108`](https://github.com/nucleus-os/nucleus/actions/runs/49225015113),
`collider build 'wasm.module.*' wasm.input wasm.geometry wasm.time wasm.paint --reproduce`
on a separate Linux checkout reproduced the published Swift modules and
object files for all four owners and all four linked Wasm executables
byte for byte.

After [hosted execution](https://github.com/nucleus-os/nucleus/actions/runs/49218347941)
at `f009eb3e`, `collider build wasm.input wasm.geometry wasm.time --reproduce`
on the separate Linux checkout reproduced all three published binaries
with the digests recorded here.

The initial plan preserved all 1,247 existing keys and added two Linux
tests job tasks. A fresh isolated store executed the Linux framework
compile and link, cross-build and comparison. A warm repeat reused all
four. Independent stores produced identical 7,192,238-byte commands
(SHA-256 `e98abeafbb5abc59775bdc371c55a0e62c6ab3cadbf11a44742acc99b1ed6708`)
and identical records. Disable incremental LLVM code generation on clean
builds to remove the path-dependent hash. A control link without section
garbage collection produced 7,578,140 bytes and the check rejected
`clock_res_get` before execution. Repeat this comparison when changing
link policy.

[Hosted CI](https://github.com/nucleus-os/nucleus/actions/runs/49215831589)
passed the comparison with the declared Linux toolchain. After publication,
`collider build wasm.input --reproduce` on a separate Linux checkout
matched the hosted binary byte for byte. The native libraries on that
machine differed from the declared packages, so the local native
comparison used its own key. Repeat binary reproduction independently
of native toolchain matching.

Use a clean store, then a warm repeat. Compare actual keys, interfaces,
linked payloads, imports, executed actions and pass records. Exercise an
unavailable SDK, a wrong checksum and disallowed native imports. Check
offline replay and clean checkout reproducibility. Never treat a missing
runner, skipped execution or software-only adapter as hardware evidence.

| Single change | Required effect | Reusable controls |
| --- | --- | --- |
| Wasm SDK or target feature | Rebuild affected target modules and relink | Host tools and native products |
| Browser loader or DOM adapter body | Repackage or rebuild the adapter and rerun host tests | Independent Wasm consumer, native WebGPU and shared Swift compiles |
| WGSL binding layout | Regenerate dependent shaders, validate bindings and rerun draws | Unrelated UI and native shaders with different sources |
| Browser engine version | Rerun its environment-dependent tests | Identical application bytes and compiler results |
| Linux evdev translation | Revalidate Linux input | Portable Wasm, browser mapping, Mac host and UI compilation |

Report uncompressed and transferred sizes of code, runtime, fonts, assets
and loader separately. Record cold and warm initialization, input response,
frame interval distribution, missed opportunities, JS crossings and bytes
copied, peak linear memory, GPU allocations, queue depth and retained
handles after repeated detach. Fix the device, adapter, browser build,
origin policy, viewport, scale, power mode and workload. Establish a
baseline before optimizing and investigate regressions at equal quality.

## Browser bindings

The [JavaScriptKit 0.64.0 manifest](https://github.com/swiftwasm/JavaScriptKit/blob/0.64.0/Package.swift)
provides JS interop and event-loop products. Its macro dependency
introduces host SwiftSyntax work. Account for that work separately from
the target runtime. The [BridgeJS documentation](https://github.com/swiftwasm/JavaScriptKit/blob/0.64.0/README.md)
marks the plugin experimental. Track generated Swift, JS, tool inputs
and runtime compatibility in Collider if selected.

[WebAPIKit 0.2.0](https://github.com/swiftwasm/WebAPIKit/blob/0.2.0/Package.swift)
declares JavaScriptKit from 0.29.0 up to the next major and uses Swift 5
language mode. Its [DOM bindings](https://github.com/swiftwasm/WebAPIKit/blob/0.2.0/Sources/DOM/Generated.swift)
include frame requests, listeners, keyboard and composition events and
selection. Its [WebGPU bindings](https://github.com/swiftwasm/WebAPIKit/blob/0.2.0/Sources/WebGPU/Generated.swift)
include adapter requests, async pipeline creation and current textures.
The WebGPU target also pulls in DOM, WebAudio, WebAnimations and WebGL1.
Run the [comparison](../../../collider/internal/wasm/check/dom_test.go)
on Linux from `collider/`. Set either variable alone to isolate a trial.

```sh
NUCLEUS_DOM_TRIAL=1 NUCLEUS_HISTORY_TRIAL=1 collider --go-tool test -v -timeout 10m -count=1 ./internal/wasm/check
```

On 2026-12-14 the Swift 6 [probe](../../../platforms/web/qualification/dom/Probe.swift)
used the application's pinned runtime. Collider acquired verified archives
before isolated compilation. The typed build added JavaScriptBigIntSupport
and WebAPIKit's ECMAScript, WebAPIBase and DOM in their declared language
modes. Neither build needed SwiftSyntax or a macro plugin.

| Binding | Raw linked Wasm bytes | JavaScriptKit calls per warm batch | Clicks delivered across two dispatches |
| --- | ---: | ---: | ---: |
| JavaScriptKit 0.64.0 | 8,391,457 | 96 | 1 |
| With WebAPIKit DOM 0.2.0 | 65,334,447 | 97 | 2 |

Each batch checks a missing method and a thrown selector error through
JavaScriptKit, a null query, a button listener and frame cancellation.
The [driver](../../../platforms/web/qualification/dom/probe.js) counts
calls into the JS import table on the second run. These are probe costs,
not application frame counts. Both variants reached the next animation
callback without firing the cancelled callback.

Keep JavaScriptKit and browser-owned listener handles. WebAPIKit wrapped
the same Swift closure separately for add and remove. Dispatch after
removal still invoked it. The typed binary also required 17 extra SDK
descriptor and path imports starting with `fd_fdstat_set_flags`. Only the
diagnostic driver supplied throwing imports. None ran. A successful
comparison records this failure of the typed candidate. Reopen on
binding or generator changes when removal suppresses the second click,
callback retention returns to baseline, imports fit the audited host
and the linked cost justifies adoption. Qualify WebGPU separately.

## Returning application

Run `collider test wasm-app.linux-x86_64`. The [app comparison](../../../integration-tests/wasm-app/main.swift)
builds the same `@main` App declaration for Linux and Chromium. The
fixture provides the App entry and an InMemoryAppHost in each assembly.
It imports NucleusApp and NucleusUI directly. Public Nucleus umbrella
launch and a deployable host remain separate work.

The [browser driver](../../../platforms/web/qualification/application.js)
compiles the reactor asynchronously through the shared loader, connects
SwiftRuntime, calls `_initialize` once and invokes the compiler's
`__main_argc_argv` through `bridge.main()`. Swift installs
[JavaScriptEventLoop](https://github.com/swiftwasm/JavaScriptKit/blob/0.64.0/Sources/JavaScriptEventLoop/JavaScriptEventLoop.swift)
with a four-millisecond yield interval before starting the scene.
Application startup returns to JS. Neither host drains a nested queue.

The original reactor reached the next timer turn with an unfinished
paste. With the executor installed, a suspended ordinary main-actor
paste resumed and produced `newé` on both targets. An explicit task
executor still exercises independent cancellation of a late image fetch.
Keep these checks distinct.

1. Require coalesced demand at launch. Cancel the animation ticket,
   background the scene and yield through a timer. Resume with a new
   ticket, restore key status and resize from 180 to 224 points. Check
   focused input, frame timestamp, visible publication, semantic focus
   and denial of a cut without data loss.
2. Start a paste and marked text, then disconnect during the read.
   Remove the JS callback by identity, release its one-shot Swift
   closure and resume the continuation once. Verify the old session
   retires, composition ends and stale semantic actions fail.
3. Reuse the scene number and start a new read. Deliver the cancelled
   image and old read after reuse. Grow unshared Wasm memory by one page
   with the new read pending. Check the previous buffer is detached,
   deliver UTF-8 text through a promise and reject a duplicate reply.
   Record a second animation frame and verify the updated accessibility
   value. Require an empty callback table at shutdown.

On 2026-12-14 full Swift 6.4.3 and Chrome Headless Shell 159.0.8154.59
matched native Linux with GPU access disabled. Sixteen fresh profiles
passed with the same app bytes. A 60-second virtual clock budget
occasionally expired before the first animation callback. The app gets
300 seconds of virtual time within the unchanged real process deadline.
Declare UTF-8 before the inline script. Without it Chrome decoded the
non-ASCII reply as two characters.

The [binding task](../../../collider/internal/wasm/bindings/kit.go)
builds the dynamic API and event loop from JavaScriptKit 0.64.0 with
their C modules and matching 45,006-byte runtime. The linked Wasm measured
14,080,071 bytes. It imports 17 SDK functions, 26 JavaScriptKit functions
and 35 BridgeJS intrinsics. As in [upstream assembly](https://github.com/swiftwasm/JavaScriptKit/blob/0.64.0/Plugins/PackageToJS/Templates/instantiate.js),
any use of the latter traps in this configuration. No macro plugin or
SwiftSyntax build runs. Any blocking poll fails the comparison.

For the browser-only checks, use the same instance.

1. Suspend the primary root. Mount another scene with the same scene
   number in a same-origin iframe. Exercise persisted hide and restore
   while frozen. Remeasure focus, scale and border-box width on resume.
   Remove the element, reuse its slot and send input to both elements.
   Require only the new listener to run. Navigate the iframe and verify
   exactly one retirement per mount. The two peer publications supplement
   the two native comparisons. This target records visibility without pixels.
2. Cancel before provider registration, reenter Swift synchronously from
   JS and catch promise rejection. Resume 256 promises in 16 main-actor
   batches with an explicit timer yield per batch. Require keyboard input
   from an unrelated timer before completion. This tests cooperative work
   under load. Arbitrary Swift code can still monopolize the thread.

The opt-in [history trial](../../../platforms/web/qualification/history.mjs)
uses Node and installed Chrome under `/opt/google/chrome` in a disposable
headless profile with GPU disabled and private loopback only. Navigate to
another page and call `history.back()`. Require persisted pagehide and
pageshow, a hidden document, suspension, renewed frame demand and the
original reactor completing paste. Reject a second launch. Chrome 159
restored the scene. A ticket sometimes ran before navigation, leaving
no damage on return. Invalidate on persisted pageshow even in that case.
The pinned headless shell exercises scripted transitions on every run.
Clipboard permissions and provider replies remain simulated in the
recording host. The [browser service trials](#browser-service-trials)
use Chromium's clipboard in the isolated display.

An isolated cache executed all ten comparisons. NucleusUI retained
`cbc7577e0194` and the frame retained `110126b846d8`. The binding build
`6ba3960513c3` reused the same runtime bytes. Application `9f602810b86b`
ran as comparison `aef6fa25d705`.

Run the [browser replay](browser-graphite-trial.md#replay-on-linux)
after changes to the portable framework closure, SecureMemoryC,
text editing or layer insertion. Keep retained controls and the
trial's synchronous scene teardown separate from application launch
and job resumption.

## Host and services

Use [Orbit Studio](browser-graphite-trial.md#orbit-studio) as the
retained-control integration fixture. Check that browser pointer
events reach the scene, that a drag moves the focused slider, that
the next key changes the value and that a button restores the original
artwork. Resize and exercise the repositioned controls. Continue to
test the host lifecycle independently of rendering.

Use the [landscape comparison](browser-graphite-trial.md#matched-captures)
for retained rendering across Linux raster and WebGPU. Check animated
terrain, within-window blur, lens capture, disabled controls and reset.
Repeat the matched states when a framework effect API replaces either
private trial extension.

Repeat the [returning application](#returning-application) for lifecycle
or executor changes. Compare a small direct import at the hot boundary
when bridge costs warrant it. Record retained objects and data movement.
Use [animation callbacks](https://developer.mozilla.org/en-US/docs/Web/API/Window/requestAnimationFrame)
with delayed and missing turns. Test without cross-origin isolation,
workers, shared memory or GPU. Validate [shared memory deployment](https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/SharedArrayBuffer)
only for an optional measured configuration.

Replay hidden, resumed, detached and restored pages. Include a stale
callback after reuse of a root ID, memory growth during transfer, pending
permissions on detach and cancellation before provider registration.
Check that late results release storage without mutating the new root.
Bound the work per turn and verify an unrelated input still progresses.

## Rendering decision

The [Web Phase 4 trial](browser-graphite-trial.md#web-phase-4-qualification)
passed native offscreen WebGPU, direct Swift and Graphite controls,
the full portable frame stream and recovery with pending work.
The returning application kept one Swift scene through device loss and
canvas replacement. The [normal settings replay](browser-graphite-trial.md#normal-browser-acceptance)
passed on Wayland. Repeat it on browser or renderer changes and retain
the failed images on any pause mismatch. Keep the zero-WASI gate open until the
generated glue and the entire portable suite pass the import audit.
Repeat the [attachment pressure trials](browser-graphite-trial.md#reducing-attachment-pressure)
on resize in both directions. Compare moving and static samples with
native raster and the original GPU strategy. Inspect tile edges, glyph
coverage, mask uploads and resource reuse independently of queue time.
Repeat the [procedure](browser-graphite-trial.md#replay-on-linux)
on toolchain changes. Preserve the separate region comparisons, native
offscreen control, tile boundary checks and recovery during pending work.

At [Skia 8545bf8a](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/)
the [CanvasKit build](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/modules/canvaskit/compile.sh)
selects Graphite and Dawn for WebGPU and disables Ganesh.
[Its link settings](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/modules/canvaskit/BUILD.gn)
use Emscripten `USE_WEBGPU` and Asyncify.
[The Dawn pipeline](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/dawn/DawnGraphicsPipeline.cpp)
lowers SkSL to WGSL. [Queue submission](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/dawn/DawnQueueManager.cpp)
has a distinct Emscripten completion path. Audit every reachable wait,
including [busy waits](https://skia.googlesource.com/skia/+/8545bf8ac90e133321053bad6cce3f8c33788984/src/gpu/graphite/dawn/DawnAsyncWait.cpp),
pipeline creation, readback, loss and destruction.

The [Nucleus prebuilt](../../../collider/internal/skia/prebuilt.go)
disables Dawn. Its [current bridge](../../../backends/skia/Sources/SkiaGraphiteBridge/Graphite.cpp)
uses native targets and synchronization. [Native Dawn](https://dawn.googlesource.com/dawn/+/refs/heads/main/README.md)
and [Emdawnwebgpu](https://dawn.googlesource.com/dawn/+/refs/heads/main/src/emdawnwebgpu/pkg/README.md)
provide distinct routes to WebGPU. Verify the exact Emscripten port,
header revision and API used by the pin. A current port cannot be
assumed interchangeable with the CanvasKit recipe.

Run the acceptance workload in the installed browser with a fresh profile
and normal graphics selection. Record the actual window system, browser
compositor, WebGPU adapter, interop status and driver. On Linux include
native Wayland with OpenGL compositing and Vulkan WebGPU where available.
Check device creation, a plain canvas clear, presentation of the same
frame through Graphite, resize and sustained motion. Verify displayed
pixels and check device and kernel logs. Hidden pages, forced Vulkan,
blocklist bypasses and software adapters cannot establish desktop
acceptance. Report unavailable WebGPU without asking users to change
browser settings.

1. Establish a reference using [WebGPU](https://www.w3.org/TR/webgpu/)
   and [WGSL](https://www.w3.org/TR/WGSL/). Compare a native offscreen
   draw and a browser draw. Check asynchronous diagnostics, alignment,
   limits, premultiplied alpha, format and readback. Exercise invalid
   shaders, absent features, refused device, uncaptured error and loss.
2. Build the pinned WebGPU Graphite path in isolation. Render shaped
   text, clipping, image upload, mask, blend, a destination-dependent
   effect and a changing scale. Confirm the GPU path actually ran.
   Inspect shader output, font data, completion and resource release.
3. Drive the same workload from Swift. First test whether a common
   toolchain and runtime can link the required interfaces. Inspect
   libc, C++ runtime, exceptions, allocator ownership, startup,
   memory, tables, imports and callbacks. WASI and Emscripten both emit
   Wasm. That fact gives no common object ABI. If incompatible, test
   separately instantiated modules exchanging bounded batches through
   explicit JS imports. Pass owned byte ranges and opaque IDs, never
   pointers between memories. Measure copies, crossings, download cost
   and whether a single device and queue authority can be maintained.
4. For any missing operation test the equivalent Nucleus execution path
   using browser WebGPU directly. Compare against identical reference
   images, text metrics, command counts, startup and steady-state costs.
   Reject routes requiring synchronous main-thread waits, duplicate UI
   semantics, per-primitive JS round trips or inaccessible completions.
   If no candidate passes, record the failed operation and keep the
   renderer gate open. Native and portable work retain their own gates.

For each candidate replace the canvas during loading and between frames,
change scale and color configuration, drop a frame, simulate device loss
and detach with submitted work. A [current texture](https://developer.mozilla.org/en-US/docs/Web/API/GPUCanvasContext/getCurrentTexture)
is scoped to its presentation opportunity. Demonstrate redraw with no
preservation, stale completion rejection and bounded resources. Separate
pixel correctness, queue progress and observed display behavior.

## Browser build products

On Linux resolve the opt-in tasks by exact name. Inspect the first
plan, then repeat the plan after building to verify reuse.

```sh
collider plan web.site.notes
collider build web.site.notes
collider plan web.site.notes
```

The [SDK](../../../collider/internal/websdk/sdk.go) builds the full Swift
standard library for Emscripten under fixed sandbox paths and packages
the resolved Clang resources. Two local builds across a formatting
change produced the same SDK tar digest beginning `2dfb58131d61`.
The [bindings](../../../collider/internal/webkitbindings/kit.go) consume
the SDK tree digest and provide the matched executor, objects, modules,
C headers, import declarations and JavaScriptKit runtime. Keep the
WASI comparison independent. The [port](../../../collider/internal/webport/port.go)
owns the Emdawn archive and device-loss patch.

The [compiler](../../../collider/internal/webcompiler/compiler.go)
stages the pinned host tools once. Mount the tree read-only in each
browser compilation. Each link gets a private writable Emscripten
sysroot and the same fixed sandbox paths. The recipes key the Node
executable by digest and check the Field Notes fallback font against
its pinned digest. Acquisition precedes offline compilation.

| Product | Reuse boundary |
| --- | --- |
| [web.skia](../../../collider/internal/webskia/skia.go) | Graphite, SkParagraph, shaper and dependency archives with matching headers and Roboto. Include the libpng prebuilt configuration header. |
| [web.frameworks](../../../collider/internal/webframework/tasks.go) | One ordered portable closure of Swift modules, objects and native bridges. A framework source edit rebuilds the closure. |
| web.host | Swift application host and document module. No Skia or fixture inputs. |
| [web.renderer](../../../collider/internal/webrender/render.go) | Shared drawing and text objects, Swift macro plugin and adapted importer headers. |
| [web.app.<name>](../../../collider/internal/webapp/app.go) | One matched loader and Wasm pair for each of browser, showcase, land, orbit, pelagia and notes. Only the last three consume the application host. |
| [web.site.<name>](../../../collider/internal/website/site.go) | One static directory per runnable page, including its matched application, runtime files and resources. |
| [web.distribution](../../../collider/internal/webapp/distribution.go) | Generic application assembly, toolchain requirements and runtime for the external Web SDK. |

The grouped build and `web-products` run `TestBrowserApplicationReuse`.
Resolve the SDK closure alongside the controls and reject any source
under `platforms/web/trial/` in an SDK task. Change the Landscape fixture’s
Terrain.swift and require only its link and site to change. Change the
application scene or image decoder and require only Field Notes, its
site and the SDK to change. Change Pelagia and require only its own
link and site keys to change. Change the survey and require only the
Field Notes site to change. Change the host source identity and require
the host, SDK, three hosted controls and their sites to change.
Hold host bytes constant and require all clients to remain reusable.
Compare the warm plan with both export runs. The Linux plan reused all
21 products including the SDK. A host edit that changed the Field Notes
binary left the Orbit and Pelagia sites reusable after relinking.

An edit to the [browser runtime](../../../collider/internal/webruntime/runtime.go)
such as a canvas change requires a fresh runtime, SDK package, all five
sites and host tests. It must leave all
binary products reusable. A changed SDK tree must reach JavaScriptKit.
An unchanged tree after a recipe edit must leave JavaScriptKit reusable.
Check these edges with `TestBrowserCrossBuildSelectionAndReuse` in the
Collider catalog tests. The opt-in products require local Linux tools.
No hosted or native configuration selects them implicitly.

## Static browser sites

Select `web.site.notes`, `web.site.orbit`, `web.site.pelagia`, `web.site.land`
or `web.site.showcase`. The measurement harness uses `web.app.browser`
directly. Export a site and serve the extracted directory on loopback.

```sh
collider build web.site.notes --output "web.site.notes:tree=$PWD/.nucleus/notes-site.tar"
site=$(mktemp -d)
tar -xf .nucleus/notes-site.tar -C "$site"
python3 -m http.server 8000 --bind 127.0.0.1 --directory "$site"
```

Open [the directory](http://127.0.0.1:8000/) with its trailing slash.
Use HTTPS outside loopback. Serve Wasm as `application/wasm` and modules
as JavaScript. All paths resolve relative to the site or importing module.
Field Notes serves `survey.txt` beside `index.html` for import.
Revalidate both files. Executable assets share a directory named by the
SHA-256 digest of the payload. Cache that directory immutably. Publish
it before replacing the index and retain previous directories for clients
still using earlier pages.

The [grouped replay](browser-graphite-trial.md#replay-on-linux) exports
`products/web.site.<name>/` under `.nucleus/web-trial/`. Chromium loads
each site at `/apps/<name>/` through Python's static HTTP server.
`probe-static-notes` checks the rendered page, imports the survey and
reloads. Separate fault tests control request timing and failures.
Exercise upgrades, missing assets and restrictive policies separately
before claiming deployment support.

## Browser presentation

The [Graphite session](../../../platforms/web/Runtime/graphite.js) borrows a
target for one synchronous submission. The queue fence returns later.
Each fence retains its device identity. A retired completion cannot poll
the new context, return capacity to it or publish a frame. Release
device images before draining the lost context. Destroy a replacement
that arrives after close.

The [canvas surface](../../../platforms/web/Runtime/canvas.js) owns
configuration, scale, resize observation and canvas listeners. Detach
before replacement. Only a failure to wrap the current texture before
Swift input dispatch permits retry. Reconfigure on the next animation
turn and fail on a second rejection. Keep the pending input until a
submission succeeds. Page teardown belongs to the application.

During `probe-notes`, use controlled promises and a test surface to
force out-of-order fences, stale completion after replacement, shutdown
during acquisition and two consecutive texture rejections. Require one
retry. These checks exercise ordering independently of GPU timing.
Verify actual drawing and device replacement separately with Orbit,
Pelagia and Field Notes on the hardware adapter.

## Browser application host

Run the [grouped build and checks](browser-graphite-trial.md#replay-on-linux).
The `web.host` task compiles [WebHost](../../../platforms/web/Sources/WebHost/WebAppHost.swift)
once after `web.frameworks` using `web.javascriptkit`. Orbit, Pelagia and Field Notes link the
same object. Their assembly supplies the text backend and renderer.
The [runtime](../../../platforms/web/Runtime/application.js) lends a
launch binding for the synchronous install call. Each host retains its
own driver and optional document. No installation slot survives the call.
The [notebook adapter](../../../platforms/web/trial/notebook.js) owns
Field Notes file naming, locking, conflict checks and survey requests.

In `probe-notes`, hold the Wasm response open. Request frames twice
without capacity, resume twice and require one frame. Request another
inside that frame while blocked. Deliver a persisted pagehide and resume
to receive the pending frame. Queue one more and deliver two terminal
pagehide events. Require exactly two frames, no mounted application and
a closed response stream. Navigate to a fresh document at the same
origin, then run the full Field Notes checks. A fragment change alone
keeps the detached document. After launch, verify canvas replacement
retains the scene and terminal close revokes the clipboard and notebook.

## Retained paint and recording

The [Swift executor](../../../platforms/web/Sources/WebRendering/RetainedPaint.swift)
runs the scene, evaluates animations and walks one retained snapshot.
Replay opaque paint quads with their unclipped destinations and clips.
Skip transparent quads. Reject partial layer opacity and unsupported
operations. The landscape fixture supplies its material and effect
handlers. Field Notes supplies its bounded PNG decoder. These sources
compile alongside the rasterizer without adding an SDK module.

The [application entry](../../../platforms/web/Sources/WebRendering/WebFrame.cpp)
wraps the borrowed canvas texture before dispatching input. It shares
[device ownership and submission](../../../platforms/web/Sources/WebRendering/GraphiteDevice.cpp)
with the measurement controls. Keep the canvas borrow synchronous.
Allow tiled replay only for independent regions. Release device images
before retiring the recorder.

Run `probe-record-notes` and `probe-notes` in the grouped suite. Both
load the same Field Notes Wasm and launch the same Swift host. In the
first, require Chrome to report WebGPU disabled and return no adapter.
The presence of `navigator.gpu` alone does not establish availability.
The [recording target](../../../platforms/web/trial/Recording.cpp)
rejects a live Graphite recorder. Require a nonempty SkPicture on launch,
edit the Observation field, verify another frame and resize from 1340
to 390 CSS pixels. After terminal pagehide require removal of the editor
and no more frames on resize. Chrome 159 recorded 123, 125 and 125
operations respectively. Counts are diagnostic. This exercises host
and paint behavior without presenting pixels. The second probe checks
hardware drawing, device recovery and interaction independently.

## Field Notes

Compile the [external client](../../../integration-tests/web-application/FieldNotes.swift)
unchanged with only `import Nucleus`. Its `App.main()` selects the
platform host. The [browser assembly](../../../platforms/web/Sources/WebApplication/Launch.swift)
installs the executor and host first. The first scene occupies one owned
document region. Reject a second scene. A canvas replacement retains the
scene, semantic elements and image source. Release device textures before
retiring Graphite. Terminal detach disconnects the scene and input listeners.

Run `collider build framework.FieldNotes.release.linux-x86_64` on Linux
and `collider build framework.FieldNotes.release.macos-arm64` on macOS.
The Linux virtual compositor check is
`collider test gpu-drm.linux-x86_64 --filter gpuDRM_fieldNotesPresentsItsCover`.
Select the qualified DRM node. Check the orange sun at 1.5×, focus the
editor and send seven Tabs through the virtual seat. Verify the selected
row on screen after End, Up and Home and check for a clean exit.
The Linux check passed. The same source built on macOS arm64.
Native compilation alone does not establish runtime parity.

Follow the [browser recipe](browser-graphite-trial.md#replay-on-linux).
Install Ubuntu's `fonts-dejavu-core` for the digest-checked fallback.
The grouped suite exports `web.site.notes` and runs `probe-static-notes`,
`probe-record-notes` and `probe-notes`.
To serve the verified snapshot, run the following from `collider/` and
open [Field Notes](http://localhost:8792/).

```sh
WEB_TRIAL=notes collider --go-tool test -v -count=1 -timeout 0 ./internal/webtrial
```

The Chromium probe uses an isolated X display and the hardware adapter.
It checks a single accessible textbox and add button, pointer focus,
IME cancellation and commit, combining marks and a surrogate pair,
UTF-16 caret position, undo and redo, click and keyboard submission,
wheel movement, touch cancellation, narrow layout, device replacement
and a cancellable thumbnail request. Compare the 108 × 54 image region
before and after replacement, and check the sun disappears on cancellation
and returns on reload. The fixture uses a bounded PNG decoder and uploads
once per live handle and device. The [document adapter](../../../platforms/web/Runtime/document.js)
uses the real input as its accessible editor. The Swift semantic tree
owns identity and actions. Keep secure fields out of this limited projection.

Run `probe-orca-notes` separately with Orca, AT-SPI and dbus-run-session
installed. It starts a private session bus inside the isolated X display
and requests Chrome's renderer accessibility tree. No user profile,
desktop bus or audio device enters the test. Inspect
`.nucleus/web-trial/probe-orca-notes/speech.log` for the synthetic input.
Orca 51.0 with AT-SPI 2.62 and Linux Chrome 159.0.8154.58 announced
“Observation” and “entry” on focus, “Add note” and “button” on Tab,
then “Observation” and “entry” on Shift+Tab. Each focus transition
produced one control name. Orca also read back the edited text.
This checks Orca's speech output before audio synthesis. Human review
of navigation, audio, live updates and editing remains open.

On wasm32 the old caret query compiled to an unconditional trap because
`Int(UInt32.max)` overflows. Clamping directly to UInt32 restored text
editing. Roboto alone lacked Arabic and supplementary glyphs. Embedded
DejaVu Sans rendered the mixed Arabic and numeric row and the moon glyph.
The original wave emoji remains outside this font set.

Use Find to search the Swift observation model. The app holds a separate
query editor, so Done restores the draft. Enter and Next wrap across
matching rows. The viewport mounts a bounded set of labels. The append-only
model uses insertion indices for identity. The probe checks that the last
observation is absent from the DOM, searches for “BIOLUM”, verifies the
row appears and samples its highlight on the canvas. It traverses three
matches, wraps, tries a missing query and checks the original draft.
Each result denotes a row. Substring geometry and normalized case folding
remain open.

## Field Notes interaction

The Swift list owns selection and one Tab stop. Project visible options
and the active option with stable IDs, positions and the full list size.
Check Tab order from the editor through Add note, Hide cover, Find, Copy,
Paste and Import to Observations, then reverse direction. In `probe-notes`
check the selected option in Chrome's accessibility tree, sample the End
highlight and verify that Home restores the first option's ID after recycling.
Orca announced “Observations” and “List with 14 items”. End, Up and Home
announced Bioluminescence, Last light on the reef and Second entry.
Typing logical “p” on physical KeyQ selected Pacific sand dollars.

Type immediately after clicking the editor. Waiting for the next frame
to focus the DOM input sometimes sent the first keystroke to the previous
button. The adapter now synchronizes focus during the pointer gesture.

Increase the root font from 16 to 24 CSS pixels. The field grew from
44 to 53 pixels and rows from 60 to 90. Check the selection pixels and
select the moon backwards at UTF-16 offsets 7 to 5 in “Café 🌕 شاطئ”.
Update marked text from “か” to “かな”, resize from 390 × 820 to 390 × 420,
commit “é” and undo. Send keydown and keyup in one turn, then redo and
undo through Chromium. Require the original text and backward selection
after both undos. The host must project history changes synchronously.
Otherwise keyup can send the old caret at offset 6 into the restored
surrogate pair and collapse the selection to offset 5. The matching
`TextFieldTests.mixedScriptCompositionSurvivesTextScalingAndResize` trace
passed in UITests on Linux x86_64 and macOS arm64.

Run `probe-ime-notes` separately on Linux with IBus, its GTK input
module and Unicode extension, dbus-run-session, XTest and libpng.
The isolated X display and private bus start IBus with the US layout.
XTest sends Ctrl+Shift+U and 1f315 twice. Check the intermediate
“u1f315” both times. Escape cancels the first and Return commits the
second. Require exactly two composition endings, empty then 🌕, a
UTF-16 caret at 2 and an empty editor after Ctrl+Z. This passed with
IBus 1.5.34 and Linux Chrome 159.0.8154.58. GTK simple alone committed
the character without exposing those preedit updates.

On macOS run `collider test MacHostTests.macos-arm64`.
`editorAndVirtualListShareKeyboardFocus` passed with native key records
for an unmapped key carrying “é”, Tab, End, Up, Home, logical “p” on
physical Q and Shift+Tab. The in-memory scene checks focus, selection,
scroll and preserved editor text. The [AppKit view](../../../platforms/macos/Sources/MacHost/MacSceneView.swift)
forwards key records and lacks an NSTextInputClient implementation.
Keep marked-text integration with the Mac host.

Check system IME candidate placement, mobile keyboards, native macOS
window interaction, late fonts,
bidirectional wrapping, larger scales, contrast, secure input and
assistive navigation beyond these controls before claiming equivalence.

## Browser service trials

Run `probe-notes` or the grouped suite on a disposable origin. Use
the isolated display for clipboard tests. The [Swift adapter](../../../platforms/web/Sources/WebHost/WebDocument.swift)
implements NucleusUI's asynchronous pasteboard contract. The Copy and
Paste buttons use the shared editor commands. Ordinary keyboard gestures
stay with the real input. Clearing every clipboard representation is
unsupported. The controller selects the full draft for Copy when no
range is selected.

Check that Swift reaches the clipboard during pointer dispatch with
user activation. Grant clipboard read in the disposable profile, copy
the draft and paste over a selection. Revoke permission and require
the failure message with the original contents intact. A duplicate
selection event used to invalidate the suspended paste. Synchronize
keyboard selection before projection and suppress unchanged ranges.
Simulate persisted and terminal pagehide. Require the former to keep
the region and the latter to disconnect the scene, remove the semantic
nodes and reject another request through a retained provider.

The [browser provider](../../../platforms/web/Runtime/services.js)
also tests same-origin fetch and the origin private file system directly
in Chromium. The fixture uses only private loopback, omits credentials,
rejects redirects and limits UTF-8 payloads to 64 KiB. Check successful
fetch, HTTP 404, cross-origin rejection, oversize rejection, one aborted
request alongside a live sibling and cancellation on owner close. Save
multilingual text, reopen from a new owner with networking disabled and
require the fetch to fail. Override the origin quota to 1 KiB, attempt
a 64 KiB overwrite, restore quota and verify the original file before
removing it. Never expose a provider handle to application code.

The provider also reads a user-selected UTF-8 file. Check denial without
activation, exact survey contents, cancellation and rejection over 64 KiB.
DevTools supplies activation and intercepts Chrome's file chooser in the
isolated namespace. Explicitly cancel the chooser. Assigning an empty
file list to a fresh input produced no event. This provider check leaves
the application's Import action on its loopback survey.

Cancellation suppresses delivery and cannot retract a completed write
or dismiss a browser prompt. Check human picker interaction, activation
expiry, multiple regions and navigation during writes before claiming
equivalence.

## Notebook storage and import

The [application](../../../integration-tests/web-application/FieldNotes.swift)
and its [Swift contract](../../../integration-tests/web-application/NotebookServices.swift)
are identical across hosts. Collider selects one companion source in the
external client compilation. The [native adapter](../../../integration-tests/web-application/NotebookProvider.swift)
uses Foundation and the [browser adapter](../../../platforms/web/trial/NotebookProvider.swift)
uses JavaScriptKit. Keep this contract local to the fixture. No public
framework API or production dependency changes.

Open [Field Notes](http://localhost:8792/) on a consistent origin. Add
observations and choose Import to retrieve a single [sample entry](../../../platforms/web/trial/survey.txt)
from the preview. The native client uses the same loopback server.
No observation is uploaded. Wait for Saved before reloading. Neither
the draft nor the twelve built-in examples belong in storage.
The browser stores `observations.txt` in its origin private file system.
The native adapter atomically replaces `NucleusFieldNotes/observations.txt`
under the user's application support directory. These are independent
stores. Keep a single native writer.

Store at most 1,024 nonempty single-line observations in insertion
order as LF-separated UTF-8, with no trailing separator. Limit each
entry to 4 KiB and the snapshot to 64 KiB. Validate the whole snapshot
before applying it. Keep writes serial and save the latest revision
again if an edit arrived during a write. Retry a failed save from memory.
Browser writers compare the last observed contents under a same-origin
Web Lock. On conflict preserve the newer file and leave local changes
visible. Reconciliation and native multi-process exclusion remain open.

The grouped `build` and `qualify` suites include these checks.

- `linux-notebook` and `linux-notebook-check` build and run the
  [native check](../../../platforms/web/trial/NotebookCheck.swift)
  against a temporary directory and private loopback server. Verify
  absence, replacement, reopening, malformed UTF-8, successful fetch,
  HTTP failure, redirect refusal and oversized response rejection.
- `probe-notes` cancels a partially delivered response, checks that
  Chrome closes the stream, takes networking offline and retries on
  reconnection. Impose a one-byte origin quota, import, verify the
  unsaved row, remove the quota and retry. Close Chrome, wait for process
  exit and restart with the same disposable profile and origin. Check
  exact rows and an empty draft. Hold the Web Lock across two
  edits, verify their file order and simulate a competing writer.
  Replace the isolated test file with malformed records and confirm
  that retry restores the repaired file without losing the draft.

On macOS run `WEB_TRIAL=macos-notebook collider --go-tool test -v -count=1 ./internal/webtrial`
from `collider/`. The same provider check passed on Linux and macOS.
Opening a missing notebook returned Cocoa's `fileNoSuchFile` on macOS
and `fileReadNoSuchFile` on Linux. Both mean an empty first launch.
Other errors still fail restoration. Chrome passed the restart check.
Native window presentation and user-controlled eviction require
separate checks.

## Chromium Find

Run `probe-find` through the same opt-in Web trial with XTest and libpng
development headers. The [fixture](../../../platforms/web/trial/find.html)
runs on loopback in Xvfb with a disposable installed Chrome profile using
default graphics settings. The [driver](../../../platforms/web/trial/find.c)
uses Ctrl+F, Return, Shift+Return and Escape. Inspect the browser bar and
page in the PNGs under `.nucleus/web-trial/probe-find`. Compare the DOM
focus, scroll and selection log. An exit code alone cannot qualify the bar.

| Chrome 159.0.8154.58 on Linux | Matches | Reveal | Canvas highlight |
| --- | ---: | --- | --- |
| Canvas only | 0 | None | None |
| Mounted semantic text | 4 | Scrolled the DOM section 315 px | None |
| Reading order including unmounted text | 5 | Scrolled to 320 px without mounting the missing paragraph | None |

Both projections found the split styled match and the independent root.
Neither exposed the synthetic secure sentinel. Forward traversal wrapped
and reverse traversal returned to the previous match. After resize, edit
and removal the displayed totals stayed at four and five in these
captures. While Find owned focus, page selection was empty. Escape
returned focus to the section with the match selected, or to the original
button on canvas alone. Keep the browser shortcut alongside the
[application search](#field-notes) for reveal and highlights. Reopen this decision
if supported APIs expose a live active range or canvas highlighting.

## External browser SDK

Build the Web preview on Linux x86_64 with the [browser build prerequisites](#browser-build-products).
Select `web.distribution` explicitly. Wildcards and native publication
exclude it. The package compiles the host and Graphite entry points once.
It consumes the browser compiler, Swift SDK, JavaScriptKit, Emdawn, Skia,
frameworks, host, drawing objects and browser runtime. Application sources,
recording entry points and the trial pages stay outside the package.

[WebApplication](../../../platforms/web/Sources/WebApplication/ApplicationScene.swift)
binds the installed scene to [WebRendering](../../../platforms/web/Sources/WebRendering/RetainedPaint.swift).
Field Notes and the SDK compile the same launch, scene, frame and PNG
sources. Pass width, height and time to `uiFrame`. Deliver input through
the document binding independently of presentation. Only the
[trial entry](../../../platforms/web/trial/TrialFrame.cpp) takes a
pointer or key action at frame time. Both entries use the same canvas
lifetime, tiling and submission code. Keep dependency patches for
[Skia](../../../platforms/web/patches/emdawn.patch) and
[Emdawn](../../../platforms/web/patches/device-loss.patch) with the
browser port.

After separating the application assembly, the extracted SDK built
Counter, Field Notes, Orbit Studio and Pelagia from clean client
directories. All four passed cold launch, interaction, resize, warm
reuse and delivery failure checks in isolated Chromium on the RTX 4090.
The Counter to Field Notes update, rollback and mixed asset rejection
passed. This replay covers the local package on Linux. It does not
qualify other browser engines or a supported release.

Run from the repository root. Use a new scratch directory. Run the native
check once for a release candidate on the same host. Only that check
resolves the native SwiftPM graph. Keep it separate when measuring first use.

```sh
work=$(mktemp -d)
collider plan web.distribution
collider build web.distribution --results "$work/results.json" --output "web.distribution:tree=$work/sdk.tar"
mkdir "$work/sdk"
tar xf "$work/sdk.tar" -C "$work/sdk"
export NUCLEUS_WEB_PACKAGE="$work/sdk" NUCLEUS_WEB_SITE="$work/counter"
cd collider
NUCLEUS_WEB_NATIVE=1 collider --go-tool test -count=1 -v -timeout 20m ./internal/webapp -run '^TestExternalApplication$'
```

The [test](../../../collider/internal/webapp/distribution_test.go)
stages just the manifest, optional lock, Swift sources and optional Web
bindings in a temporary consumer. The [counter](../../../integration-tests/web-client/Package.swift)
pins 0.9.0 and imports only Nucleus. The Swift compiler and linker see
read-only SDK mounts and client files without a checkout or network.
To repeat offline, set `NUCLEUS_WEB_CACHE` to a populated archive cache.
For another application set `NUCLEUS_WEB_CLIENT` to the absolute package
directory and choose a fresh `NUCLEUS_WEB_SITE`. Use the same archive
for every application. Compare the tar SHA-256 with the recorded output
digest before compressing it with `gzip -n`. Verify the downloaded archive
before extraction and repeat the consumer test.

Follow the [GPU and display precautions](browser-graphite-trial.md#normal-browser-acceptance).
With the qualified render node selected, run this from `collider/`.

```sh
WEB_TRIAL=probe-sdk collider --go-tool test -v -count=1 ./internal/webtrial -run '^TestBrowser$'
```

- Set `NUCLEUS_WEB_UPDATE` to another built application to exercise an
  update and rollback on the same origin. The server retains both
  generations and counts requests. Require a cold request per asset,
  zero warm requests and zero extra requests on rollback. Substitute
  valid JS and Wasm from the other application one file at a time.
  Corrupt each separately, omit Wasm, return a wrong MIME type and
  suspend then detach during its fetch.
  Require a visible error and no semantic controls on integrity failure.
- Use `probe-wayland-sdk` for normal Chrome graphics settings in a
  disposable window. Check a control response and compact layout.
  For external Field Notes run `probe-ime-sdk` and `probe-orca-sdk`
  on isolated X displays. Inspect speech output separately from audio.
- Use `probe-gecko-sdk` with `NUCLEUS_WEB_FIREFOX` pointing to the
  Firefox binary directory and `probe-webkit-sdk` with WebKitGTK 6
  MiniBrowser. Use the counter. A same-origin parent reports either
  rendered semantic content or an explicit unsupported diagnostic.
  The latter only passes the diagnostic check.

Keep the [consumer instructions](../../../platforms/web/Package/README.md)
with the archive. Validate the MIME types, origin, CSP, integrity,
cache policy and license directory on the final host.

### Web 0.9.0 preview 2

The [experimental archive](https://github.com/nucleus-os/nucleus/releases/tag/web-0.9.0-preview.2)
selects the same SwiftPM dependency as preview 1. Only this Web slice
provides the new effects at that pin. On 2026-12-16 Collider reused six
tool and library inputs and rebuilt frameworks, host, renderer and
distribution. The tar contained 123,357,184 bytes. The gzip contained
33,001,168 bytes with SHA-256
`7ea5cd2b2cb9109e5be101a1d0ebf9378ca428b7a22d1ce8ff6808d10dea245f`.

Run the packaged replay above with the counter, Field Notes, Orbit Studio,
Pelagia and Landscape. All five passed isolated hardware Chrome on the
RTX 4090. Landscape shipped 13,394,071 Wasm bytes and 112,647 JS bytes.
Pause, cycle the scene, select Ember and destroy the WebGPU device.
Require submission on a second device and an identical paused capture.
Expect aborted maps on the retired device. Verify fullscreen entry and
exit by clicking the control twice, then reset and resize. This checks
document fullscreen in isolated Chrome. The visible Wayland path, native
window interaction and assistive technology still need separate evidence.

To check the same application sources before native SDK publication,
export the platform's `sdk.slice.linux` or `sdk.slice.macos` package
output to a tar. Use a clean consumer with a dependency range accepting
the local 0.9999 patch and no lockfile. For Landscape the only manifest
change for this check was replacing `exact:` with `from:`. Set
`NUCLEUS_NATIVE_SLICE` to the absolute tar path and `NUCLEUS_NATIVE_CLIENT`
to the absolute package directory. From collider/ run
`collider --go-tool test -count=1 -timeout 20m ./internal/fixture -run '^TestStagedClient

The 2026-12-15 Linux x86_64 run used Ubuntu 26.10, SwiftPM 6.4.3,
the 2026-12-11 Swift development snapshot, Node 25.8.1 and Python 3.14.8.
The counter built for native Linux and Web from identical Swift sources.
The nine browser dependencies stayed cached on a packaging change.
The SDK tar contained 123,271,680 bytes. Its gzip file contained
32,961,225 bytes with SHA-256
`ceca4b4c8d418b68f7485710633033adf13def5c7ef74cee0bfa7255039fce4d`.
An anonymous download from the [experimental release](https://github.com/nucleus-os/nucleus/releases/tag/web-0.9.0-preview.1)
matched that checksum. Rebuilding the counter in a clean package with
the downloaded SDK and cached tools produced byte-identical site files.
All four Wasm modules export one memory and one indirect function table
each. Their imports comprise 79 Emscripten environment functions,
23 JavaScriptKit entries, 26 unused BridgeJS guards and 10 private
`wasi_snapshot_preview1` imports for clocks, randomness, descriptors
and environment access. The generated Emscripten glue supplies them.
No separate WASI runtime is deployed.

The table gives uncompressed application sizes. Downloaded tools and
the retained notices directory are separate.

| Application | Wasm bytes | Bundled JS bytes |
| --- | ---: | ---: |
| Counter with secure field transition | 13,320,237 | 109,406 |
| Pelagia | 13,345,438 | 109,406 |
| Orbit Studio | 13,329,868 | 109,406 |
| Field Notes | 13,363,287 | 110,136 |

The [independent sample build](https://github.com/nucleus-os/samples/actions/runs/49651024647)
on Ubuntu 26.04 downloaded the release and tool archives with no
platform checkout. All 81 files in the three sites matched the local
outputs byte for byte. The downloaded Pelagia site also passed the
delivery replay with Field Notes as the update. Use the
[sample command](https://github.com/nucleus-os/samples#browser-preview)
to rebuild from a checkout of the samples alone.

Chrome 159.0.8154.58 on the RTX 4090 passed the isolated Vulkan
delivery replay for all four pages. The counter updated to Orbit Studio
and rolled back using the cached counter. It rejected an otherwise
valid Orbit Studio script or Wasm paired with the wrong counter
generation. The three samples also passed
normal Wayland graphics settings with Vulkan/GL interop. The kernel
recorded no new NVIDIA Xid. Firefox 162.0 and WebKitGTK 2.52.6 under
isolated X11 reported missing WebGPU. Neither configuration is supported.

Switching the counter's public field to secure removed the input
element. Neither the DOM nor Chrome's accessibility tree contained the
synthetic private value. Restoring public mode republished the public
value. The host omits secure editing controls from its semantic projection.
This check covers redaction only.

The packaged Field Notes replay passed IBus composition, undo, mixed
Arabic and Latin editing, keyboard traversal, accessibility tree checks,
virtual selection, touch cancellation, scrolling, scaling and search.
Chrome copied and pasted the draft under permission, then preserved it
after permission revocation and again on a denied paste after transient
activation expired. This did not exercise an interactive permission prompt.
Nine PNGs matched the Phase 5 Chrome control byte for byte, covering
initial, added, scrolled, compact, list end, large text, cancelled image,
restored image and search. This comparison does not establish native parity.
Orca 51.0 announced focus, roles and list changes at the direct
`#semantics` URL. On a bare URL Orca logged that it ignored the first
editor focus during Say All. Recheck an ordinary load with real speech
output before claiming assistive support. The isolated replay records
utterances without a sound device. Human feedback, mobile keyboards,
contrast, secure editing and native equivalence
remain part of the following gate.

## Application and delivery

Use an identical source digest with only `import Nucleus`. Compare logical
layout, focus, key and text traces, undo, scroll, pointer cancellation,
selection, accessibility action results and final pixels. Cover combining
characters, surrogate pairs, RTL, IME cancellation, mobile keyboard
resizing, clipboard denial and user activation expiry. Verify tab order,
focus return, live updates and secure field redaction through the browser
accessibility tree and a real screen reader. Check text zoom, reduced
motion, contrast and keyboard-only operation.

Record named browser and OS versions across Chromium, WebKit and Gecko.
Record unsupported configurations explicitly. Establish a supported
matrix from measured results. Separate automated headless, real-device
GPU and human assistive-technology checks. Test the published artifact
on a clean origin with no checkout or private dependency, including
missing or cached assets, restrictive policy, startup cancellation and
unavailable WebGPU. Publish only the combinations that passed.`.
The test resolves an isolated SwiftPM mirror and verifies the selected
version before building. Both Linux x86_64 and macOS arm64 linked the
external executable. Keep the samples' native matrix gated on a published
tag containing the APIs.

### Web 0.9.0 preview 1

The 2026-12-15 Linux x86_64 run used Ubuntu 26.10, SwiftPM 6.4.3,
the 2026-12-11 Swift development snapshot, Node 25.8.1 and Python 3.14.8.
The counter built for native Linux and Web from identical Swift sources.
The nine browser dependencies stayed cached on a packaging change.
The SDK tar contained 123,271,680 bytes. Its gzip file contained
32,961,225 bytes with SHA-256
`ceca4b4c8d418b68f7485710633033adf13def5c7ef74cee0bfa7255039fce4d`.
An anonymous download from the [experimental release](https://github.com/nucleus-os/nucleus/releases/tag/web-0.9.0-preview.1)
matched that checksum. Rebuilding the counter in a clean package with
the downloaded SDK and cached tools produced byte-identical site files.
All four Wasm modules export one memory and one indirect function table
each. Their imports comprise 79 Emscripten environment functions,
23 JavaScriptKit entries, 26 unused BridgeJS guards and 10 private
`wasi_snapshot_preview1` imports for clocks, randomness, descriptors
and environment access. The generated Emscripten glue supplies them.
No separate WASI runtime is deployed.

The table gives uncompressed application sizes. Downloaded tools and
the retained notices directory are separate.

| Application | Wasm bytes | Bundled JS bytes |
| --- | ---: | ---: |
| Counter with secure field transition | 13,320,237 | 109,406 |
| Pelagia | 13,345,438 | 109,406 |
| Orbit Studio | 13,329,868 | 109,406 |
| Field Notes | 13,363,287 | 110,136 |

The [independent sample build](https://github.com/nucleus-os/samples/actions/runs/49651024647)
on Ubuntu 26.04 downloaded the release and tool archives with no
platform checkout. All 81 files in the three sites matched the local
outputs byte for byte. The downloaded Pelagia site also passed the
delivery replay with Field Notes as the update. Use the
[sample command](https://github.com/nucleus-os/samples#browser-preview)
to rebuild from a checkout of the samples alone.

Chrome 159.0.8154.58 on the RTX 4090 passed the isolated Vulkan
delivery replay for all four pages. The counter updated to Orbit Studio
and rolled back using the cached counter. It rejected an otherwise
valid Orbit Studio script or Wasm paired with the wrong counter
generation. The three samples also passed
normal Wayland graphics settings with Vulkan/GL interop. The kernel
recorded no new NVIDIA Xid. Firefox 162.0 and WebKitGTK 2.52.6 under
isolated X11 reported missing WebGPU. Neither configuration is supported.

Switching the counter's public field to secure removed the input
element. Neither the DOM nor Chrome's accessibility tree contained the
synthetic private value. Restoring public mode republished the public
value. The host omits secure editing controls from its semantic projection.
This check covers redaction only.

The packaged Field Notes replay passed IBus composition, undo, mixed
Arabic and Latin editing, keyboard traversal, accessibility tree checks,
virtual selection, touch cancellation, scrolling, scaling and search.
Chrome copied and pasted the draft under permission, then preserved it
after permission revocation and again on a denied paste after transient
activation expired. This did not exercise an interactive permission prompt.
Nine PNGs matched the Phase 5 Chrome control byte for byte, covering
initial, added, scrolled, compact, list end, large text, cancelled image,
restored image and search. This comparison does not establish native parity.
Orca 51.0 announced focus, roles and list changes at the direct
`#semantics` URL. On a bare URL Orca logged that it ignored the first
editor focus during Say All. Recheck an ordinary load with real speech
output before claiming assistive support. The isolated replay records
utterances without a sound device. Human feedback, mobile keyboards,
contrast, secure editing and native equivalence
remain part of the following gate.

## Application and delivery

Use an identical source digest with only `import Nucleus`. Compare logical
layout, focus, key and text traces, undo, scroll, pointer cancellation,
selection, accessibility action results and final pixels. Cover combining
characters, surrogate pairs, RTL, IME cancellation, mobile keyboard
resizing, clipboard denial and user activation expiry. Verify tab order,
focus return, live updates and secure field redaction through the browser
accessibility tree and a real screen reader. Check text zoom, reduced
motion, contrast and keyboard-only operation.

Record named browser and OS versions across Chromium, WebKit and Gecko.
Record unsupported configurations explicitly. Establish a supported
matrix from measured results. Separate automated headless, real-device
GPU and human assistive-technology checks. Test the published artifact
on a clean origin with no checkout or private dependency, including
missing or cached assets, restrictive policy, startup cancellation and
unavailable WebGPU. Publish only the combinations that passed.
