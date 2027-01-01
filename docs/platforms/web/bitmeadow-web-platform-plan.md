# Nucleus Web platform plan

Status: active. Phase 1 passed with [Foundation qualification](../../architecture/system-architecture-qualification.md#wasm-portability).
Phase 2 passed with [portable frame preparation](web-platform-qualification.md#portable-frame-preparation).
Phase 3 passed the [returning application](web-platform-qualification.md#returning-application)
and [binding checks](web-platform-qualification.md#browser-bindings) during system Phase 6.
Phase 4 passed after system Phase 6 with the [drawing checks](browser-graphite-qualification.md#web-phase-4-qualification)
and [Wayland acceptance](browser-graphite-qualification.md#normal-browser-acceptance).
Phase 5 closed with [single-window host integration](web-platform-qualification.md#browser-application-host).
Native SDK delivery is available.
Phase 6 is active. The current archive runs on one thread. Its replacement
requires [threaded rendering](web-render-concurrency-plan.md) for every
Web application. Runtime, snapshot and [worker graphics](web-platform-qualification.md#worker-graphics)
probes passed in Chromium. The [worker application](web-platform-qualification.md#worker-application)
passed with pthread Observation, NucleusUI and GPUView. The worker
[advanced published motion](web-platform-qualification.md#independent-progress)
during document stalls. Next [qualify the threaded archive](web-render-concurrency-plan.md#phase-6--qualify-the-threaded-sdk).
The [external browser SDK](web-platform-qualification.md#external-browser-sdk)
builds a version-pinned client. [Preview 2](web-platform-qualification.md#web-090-preview-2)
passed independent assembly, hardware Chromium delivery and recovery
after device loss. The external effects client needs a published native
SDK with the same graphics APIs.
Shared SwiftPM selection and verified CLI builds passed locally with
the [retained controls](web-platform-qualification.md#retained-controls).
Protected CI now selects the browser archive and combined release.
[SDK 0.0.2](https://github.com/nucleus-os/nucleus-sdk/releases/tag/0.0.2)
passed hosted qualification and public delivery. CLI v0.0.2 presented
Pelagia in headless Chromium. Application equivalence and broader
browser coverage remain open. The [Swift module comparison](web-platform-qualification.md#application-module-availability)
passed single-threaded Observation and 32-bit and 64-bit integer atomics
with a staged client in Chromium.
Swift Foundation remains open. Qualify each
additional browser and application capability before expanding support.
The [headless Foundation client](web-platform-qualification.md#headless-foundation)
passed the original portability checks. Browser, renderer and SDK
qualification follow the [execution order](../../README.md#web-applications).

## Invariant

Follow the [frame scheduling contract](../../architecture/bitmeadow-runtime-architecture.md#frame-opportunities).
Apply the [browser execution model](../../graphics/rendering-architecture.md#browser-execution)
throughout shared renderer development. Require the
[shared rendering checks](web-platform-qualification.md#shared-rendering-changes)
at each shared rendering transition, including changes after SDK delivery.
Use the browser animation callback's time for scene sampling. Leave the
submission deadline unknown. Resume after throttling without replaying
missed callbacks or adding a timer.

Build the same Swift application with `import Nucleus` for native hosts
and the browser. Keep `App`, scenes, windows, retained views, layout,
controls, responder behavior, editing, animation and accessibility semantics.
A browser deployment adds a loader and host integration. It requires no
JavaScript rewrite, parallel widget hierarchy or application render loop.

Use full Swift. Chromium is the primary qualification environment for
Nucleus Web. Run portable consumers there against native references,
starting with the Phase 1 controls in Phase 2. Keep browser scheduling,
storage, networking, permissions, input, text composition and accessibility
in the Web host. Use JavaScriptKit for application interop and WebGPU for
drawing. Measure calls, data conversion and synchronous reads across
the Swift and JS boundary. Batch work where measurements justify it
and callers still observe the required order and values.

Keep the Swift Web product independent of NitroUI, Hermes and JSI.
The [optional NitroUI SDK](../../frameworks/nitro-ui/nitro-ui-sdk-plan.md#optional-web-delivery)
runs the application, React and the shared mutation renderer in the
browser's JavaScript engine. Its [generated bindings](../../frameworks/nitro-ui/nitro-ui-platform-plan.md#web-host)
call Swift NucleusUI in Wasm. Both products retain the same loader,
JavaScriptKit browser services, threaded host, NucleusUI hierarchy
and WebGPU path. Qualify NitroUI separately after Web Phase 6 and
NitroUI SDK Phase 4. Changes confined to NitroUI must leave the
Swift-only build reusable and its downloads unchanged.

| Decision | Owner | Independence proof |
| --- | --- | --- |
| Execution target | Swift toolchain, Wasm ABI, runtime imports, memory and linking | Run portable Swift in Chromium without application bindings or GPU access |
| Application host | Browser events, scheduling, document lifecycle, user activation and services | Exercise the browser host against a recording target with WebGPU disabled |
| Rendering backend | WebGPU device, pipelines, queue, resources and completion | Draw and recover offscreen on a native WebGPU implementation with no DOM or Wasm |
| Presentation integration | Canvas configuration and the current texture for one device and canvas generation | Replace or resize the canvas without changing scene semantics or the offscreen backend |
| Product assembly | Select host, runtime, renderer, typography and presentation | Build one client source unchanged across the qualified combinations |

Keep the Swift SDK's current WASI ABI private to target assembly. Only
the loader supplies the audited runtime imports. A standalone runtime
has no product or qualification role. Browser WebGPU is reached through
the browser's API. Native WebGPU uses a native provider. Share algorithms,
test vectors and validated descriptions where behavior agrees. Keep
bindings, adapters and presentation separate. Require a working combination
before adding a module. Introduce no general plugin system, abstract OS,
universal GPU interface or browser branch inside portable UI.

## Phase 1 — Run portable Swift outside the browser

The [first comparisons](web-platform-qualification.md#swift-and-collider)
use full Swift and the matching Wasm SDK to compile
[physical keys](../../../frameworks/foundation/Sources/NucleusInput/PhysicalKey.swift),
[geometry](../../../frameworks/foundation/Sources/NucleusGeometry/Geometry.swift)
and [time arithmetic](../../../frameworks/foundation/Sources/TimeConversion/Nanoseconds.swift)
independently. The [paint comparison](web-platform-qualification.md#paint-payload-comparison)
compiles NucleusGraphics independently of input and checks byte sizes on
wasm32. The [headless client](../../../integration-tests/public-source-contracts/Sources/FoundationClient/FoundationClient.swift)
imports NucleusFoundation without package access.
Collider originally ran each linked consumer in WasmKit. Chromium now
runs these same comparisons, including the single-owner, log receiver
and disposal checks.
Use a normal native build of the same fixture as the reference. Check
the actual import section and fail on any unexpected host requirement.
A compilation of copied sample types cannot close this gate.

Give Collider separate build-machine, output-target and test-environment
inputs. A native builder runs generators, Swift, the linker and validators.
The output declares its target triple, SDK, CPU features, ABI, runtime
imports, threading and link model. A runner declares the runtime or browser
that executes it. A Wasm build requires no browser and earns no browser pass.
Declare the portable closure and the browser binding closure independently.
A host generator runs on the builder even when its output targets Wasm:
validate its target layout with a 32-bit fixture. Check generated imports,
static link inputs, assets and runtime requirements before execution.
Start on the Linux builder. Allow another builder only after comparing
artifacts and teaching the planner which job owns them.

Keep independently compiled Swift modules. Repeat the static linking and
dead stripping checks as dependencies grow. Check public source and interface
consumption with the selected compiler. Keep the existing native framework
policy. Acquire and verify tools and packages on the host before offline
actions. Track tool digests, flags, module reads, generated bindings and
runtime glue in the tasks that consume them. Separate packaging from
execution and key browser tests by the actual environment. Follow the
[build checks](web-platform-qualification.md#build-and-reuse).

The single-threaded Wasm consumer passed alongside the native controls
for 32-bit bounds, deterministic cancellation and resource disposal.
Retain these sources as controls for browser and toolchain changes.

## Phase 2 — Prove portable frame preparation

Complete. Linux and Chromium matched the [portable workload](web-platform-qualification.md#portable-frame-preparation), including delayed retirement and replacement.
Preserve the [full Swift runtime](web-platform-qualification.md#browser-runtime)
and run the same scene, damage, paint, glyph positions,
sampling and retirement fixtures on native and Chromium. Use
recorded shaping results to isolate frame preparation. Keep font discovery,
GPU device access, native pointers and framework-specific recorders out
of that closure. Validate row strides, offsets, alignment, pixel layout,
alpha, color, clipping, transforms and buffer lease bounds with checked
arithmetic. Include failure before submission and after replacement.

For this portable fixture alone, use a serial recording target with
asynchronous completion, no blocking waits and no physical display
timestamp. Feed it a target that preserves no previous pixels.
Maintain a bounded retained intermediate or redraw when reconstruction
requires it. Never infer canvas contents
from the previous frame's damage. Keep native direct scanout, explicit
synchronization, wide color and presentation feedback available to the
paths that support them.

Gate on matching semantic command order, required areas, outputs and
release counts. Prove preparation links without Skia, Metal, Vulkan,
WebGPU, a browser or the public GPU product. Record the smallest actual
drawing workload required of the rendering trials.

## Phase 3 — Return control to the host

The GPU-disabled recording host passed with full Swift. The same
application entry ran on Linux and in Chromium. JavaScriptEventLoop
resumed an ordinary main-actor paste after memory growth. Two roots
shared an instance and advanced independently. Timer input progressed
during bounded promise batches. Removal, slot reuse, navigation and
back-forward cache restoration preserved scene ownership.

Preserve the application's Swift `@main` source. Prove a host-driven
entry that initializes once, materializes scenes, returns to JS and can
receive callbacks without ending the Wasm instance. Keep loader-specific
startup and any WASI imports in assembly. Never infer a browser from
`os(WASI)` or a GPU from `arch(wasm32)`.

The browser owns the event loop. Retain the application until its explicit
owner detaches it. Schedule bounded work on the UI executor. Request one
animation callback when work is pending, coalesce invalidations and yield.
Use the frame timestamp in its own clock domain. Preserve input order and
avoid starving timers or paint with an unbounded microtask chain. On hide,
freeze or suspension, stop requesting frames and bound pending work.
On resume recheck time, scale, size, focus and resources. Handle navigation,
back-forward cache restoration, removal and multiple independent roots.
Correctness cannot depend on an unload callback.

The returning control exercised one execution thread. In the application,
keep the document responsive while [a dedicated worker](web-render-concurrency-plan.md#ownership)
renders. A suspended task permits reentry. Never block the document for a
promise, fence, semaphore, worker or nested event pump. Never hold a borrow,
lock or partially committed UI transaction across suspension or a call into
JavaScript. Return publication capacity asynchronously.

### Swift and JavaScript

Use [JavaScriptKit](https://github.com/swiftwasm/JavaScriptKit) and its
`JavaScriptEventLoop` product for browser interop and Swift task
progress. Pin one matching JS runtime. Let the browser adapter own
listener identity and cancellation. [WebAPIKit](https://github.com/swiftwasm/WebAPIKit)
failed the [listener removal check](web-platform-qualification.md#browser-bindings).
Keep bindings in browser assembly. Portable Swift frameworks and native
WebGPU have no edge to these packages. Keep JS types out of public re-exports.

Use a narrow checked JavaScriptKit call for a missing API or a binding
that loses callback identity or error information. Avoid parallel wrappers
for the same operation. Evaluate BridgeJS for measured crossings with
stable data shapes. Keep its generated code private.

Keep JS object references, promises, exceptions, typed arrays and generated
imports at the host boundary. Retain callbacks explicitly, detach
listeners and release references once. Reacquire memory views after growth.
Copy or transfer data needed beyond a borrow. Validate bounds, encoding,
numeric precision, realm and generation before using callbacks. Reentrant,
duplicate, rejected or late replies must settle an operation at most once.
Drop stale results and release their resources even after detach.

Gate on the [host trials](web-platform-qualification.md#host-and-services)
without a GPU. System Phase 6 closes the separation checks. Production
drawing and full browser services follow independently of desktop scheduling.

## Phase 4 — Select and qualify WebGPU drawing

Require drawing in a fresh browser profile with the platform's normal
graphics settings. Users must be able to open a Nucleus application
without changing browser flags, graphics backends or desktop sessions.
Keep forced backend runs as diagnostic controls. The browser's own Skia
backend is independent of the Graphite instance in the application.

The [Graphite qualification](browser-graphite-qualification.md#web-phase-4-qualification)
ran the returning Swift application in one Emscripten module. Keep
Graphite for ordered paint and browser WebGPU for independent passes.
The full frame
stream matched native raster within one channel level. Device replacement
preserved the scene and its pixels on the virtual display. Both applications
passed in Chrome on Wayland with normal graphics settings. The terrain
pause comparison passed twice after one unexplained mismatch. Require unmodified
toolchain inputs or supported upstream fixes for the Swift importer,
JavaScriptKit, Skia and Emdawn before production adoption. Audit generated
host imports separately from removal of the Swift WASI SDK.

Nucleus owns one device, queue and frame plan. Draw the final ordered
group to the current canvas texture when Graphite can produce the
complete output there. Render into owned textures when a later pass
needs to sample the result, a cache retains it or composition combines
independent producers. Preserve paint order and color rules in either
case. Compare both on the full workload before adopting a scheduling
policy. Qualify context cache pressure separately from recorder
pressure. Require bounded intermediate allocations at full output size
and measure reuse during resize before setting budgets. Qualify bounded
multisample attachments with one preparation per group. Preserve filter
neighborhoods and test text reuse across scale changes. The
[moving path comparison](browser-graphite-qualification.md#rendering-decisions)
selected GPU tessellation and region replay for large independent draws.

Use the [resolved graphics build inputs](../../collider/collider-architecture.md#skia-build-configurations)
for any Skia trial. Only the browser build draws through Graphite's Dawn
backend, on the browser's own WebGPU. No native build links Dawn.
Browser WebGPU leaves the underlying device API to the browser. A native
WebGPU trial can inform a comparison. It cannot qualify canvas presentation,
browser scheduling, Wasm C++ interoperability or Web SDK size. Keep native
WebGPU and browser portability checks independent.

Run the [rendering trials](web-platform-qualification.md#rendering-decision)
before choosing the implementation. First draw and read back a small
offscreen workload with native WebGPU. Then submit a textured, blended
frame to a browser canvas from Swift. Isolate that path from the Graphite
experiment so a bridge failure has a known owner. Prove the actual
Phase 2 workload through the candidate drawing path. Record the chosen
composition, rejected alternatives and conditions for reopening it.

Evaluate the WebAPIKit WebGPU target only for a browser path that calls
the JS API directly. Where Graphite uses an Emscripten provider, keep a
single authority over device, resource IDs and submission. Avoid a second
Swift wrapper over each GPU operation. Keep the native provider independent.

Request adapters and devices asynchronously. Derive required limits,
features, formats and usages from the workload and target. Check the
granted device. Select optional improvements separately. Return a precise
unsupported reason when required capabilities are absent. Test validation
errors, out-of-memory, device loss and loss during initialization.
Stop submissions, invalidate affected caches, retire or abandon each
lease once and recreate from retained descriptions under a new generation.
Keep map completion, queue completion and visible presentation distinct.
Bound staging bytes and frames in flight.

For browser pipelines supply validated WGSL, source diagnostics, entry
points and binding and layout metadata. Test shader compilation and
asynchronous pipeline creation failures. Key generated assets by source,
includes, generator, target features and layout. Key live pipelines by
device generation, formats, sample count, layout and specialization.
Verify host packing against shader reads. Keep Graphite's internal shaders
with Graphite. Evaluate translation for shared shader sources against
actual output and quality. Preserve native Slang, SPIR-V, Metal and
specialist APIs without requiring those formats at the browser boundary.

The integration owns canvas attachment, device configuration, supported
format, alpha and color handling, CSS size, pixel extent and scale.
Observe resizes and zoom. Handle zero or excessive extents and replacement.
Acquire a fresh current texture late in the drawing turn. Encode and
submit before yielding. Never retain it for another turn or wait for
presentation in the frame callback. The browser composites the result.
Report the submission time. Leave frame visibility unknown without
independent evidence.

Gate on native offscreen and real browser execution, correctness and
loss recovery, plus a recorded implementation decision. WebGPU here
serves the renderer. Support for a public NucleusGPU backend requires
its own consumer and [GPU review](../../graphics/bitmeadow-gpu-plan.md).

## Phase 5 — Run a complete application

Use one Swift application with an editable field, shortcuts, scrolling,
animation, images, shaped multilingual text and a cancellable load.
Run identical source on Linux, macOS and in a browser. Map scenes to
owned document regions. Treat additional top-level windows and privileged
operations as host capabilities. Specify focus, attachment, close and
teardown. Keep process control, raw handles and desktop services in
their native products.

Translate `KeyboardEvent.code` positions into NucleusInput in the browser
adapter. Keep the logical key and modifier state distinct from text and
route unknown positions through the same text path. Use a real editing
element for selection, composition, IME candidate placement, virtual
keyboards, paste and undo. Reconcile composition and input events once.
Map UTF-16 offsets safely to Swift text boundaries. Preserve shortcuts,
dead keys, bidi text, pointer capture, touch cancellation, wheel units,
device scale and focus across document and scene transitions.

Project the existing semantic tree into accessible DOM elements with
stable identities, roles, names, state, relationships and actions. Keep
keyboard and assistive focus synchronized, including virtualized children.
Avoid duplicate announcements between the editing element and projection.
Redact secure content before bridging. Test with real assistive technology.
The canvas carries pixels. DOM elements serve browser interaction and
accessibility. NucleusUI remains the layout and behavior authority.

Use the [text interaction experiment](../../frameworks/text-interaction-architecture-plan.md#phase-1--prove-browser-find-and-define-logical-ranges)
to check browser Find against the canvas application. Chromium found
projected text but did not highlight the canvas or mount missing content.
Preserve the browser shortcut. Keep text range geometry and general search in the text interaction plan.

Model clipboard, files, persistence, network, font loading and permissions
as operations with explicit ownership, result, cancellation and failure.
Start activation-sensitive work inside the originating user event.
Handle denial, unsupported operations, revocation, quota, origin rules,
offline use and navigation. Keep provider handles opaque. Exercise font
fallback and relayout after late fonts. Preserve existing native synchronous
operations where the caller genuinely has a synchronous guarantee.

The trial established an application boundary for Chromium. It verified
Linux window interaction, browser editing and recovery, Orca speech
output, native provider behavior and macOS key routing in memory.
Keep [application equivalence](web-platform-qualification.md#application-and-delivery)
as a delivery requirement. The trial did not establish full platform parity.

### Browser host integration

Build the [application host](web-platform-qualification.md#browser-application-host)
independently from rendering. The [distribution](web-platform-qualification.md#browser-build-products)
packages both for external applications. Run real applications from the
[samples repository](https://github.com/nucleus-os/samples) for acceptance.

## Phase 6 — Deliver the Web SDK

Complete [Web render concurrency](web-render-concurrency-plan.md) through
its staged external consumer before final application equivalence and
delivery. Ship only that threaded build. Retire the old host and its
unshared SDK configuration with the replacement. Neither an unsupported
browser nor a failed worker may select a different renderer.

Keep the [application module checks](web-platform-qualification.md#application-module-availability)
on the external consumer. Qualify Foundation independently of Observation
before requiring it in shared application sources.

1. Remove the fixture lock from the browser product. Seal the browser
   archive first. The SDK commit carries its name and checksum in
   `NucleusWeb.json`. Embedding the commit in the archive would make
   the two identities depend on each other.
2. Have `nucleus build --platform web` read that descriptor at the
   SwiftPM revision and verify the download before executing its builder.
   Test a clean external client with the same manifest and lock on both
   destinations. Reject substituted assets and conflicting selections.
3. Qualify browser assembly and delivery independently. Include the
   descriptor and download in an explicitly selected SDK release after
   the browser gate passes. Verify the public CLI and samples against
   that tag before retiring the separate preview build.

After Phase 5 and [native SDK delivery](../../collider/collider-build-qualification.md#native-sdk-delivery),
publish a separately qualified Web slice from the reviewed public sources.
Keep the SwiftPM product `Nucleus`. Select target dependencies without
resolving native system packages, dynamic libraries or desktop tools.
Ship a matched toolchain and SDK requirement, runtime and JS bindings,
loader, Wasm, shaders, fonts and other assets as a coherent, digest-checked
set. Separate reusable SDK inputs from application outputs and optional
debug symbols and source maps. Record licenses, MIME types, caching,
origin, CSP and isolation requirements. Detect mismatched files and
report startup failures before accepting input.

Complete [NucleusUI graphics effects](../../graphics/ui-graphics-effects-plan.md)
with an external shader and backdrop client.
Require [application equivalence](web-platform-qualification.md#application-and-delivery)
on the supported matrix. Gate on a clean version-pinned consumer outside
the checkout, served from an [isolated origin](#web-deployment). Check
cold and warm loading, wrong asset versions, update and rollback,
browser coverage, support documentation and native SDK reuse.
At cutover update the [SDK guide](../../../sdk/package/README.md),
[SDK skill](../../../sdk/package/skills/nucleus-sdk/SKILL.md),
[Web package instructions](../../../platforms/web/Package/README.md)
and examples together. Replace plain file server instructions with a
preview that supplies the required response headers.
Native publication proceeds on its own qualified evidence.

### Web deployment

Require HTTPS or trustworthy loopback and [cross-origin isolation](https://developer.mozilla.org/en-US/docs/Web/API/Window/crossOriginIsolated).
Serve every application document, including deep links and CLI previews,
with these headers. Apply the matching embedder policy to worker scripts.

```http
Cross-Origin-Opener-Policy: same-origin
Cross-Origin-Embedder-Policy: require-corp
```

Keep runtime assets on the same origin. Permit the verified worker and
Wasm in CSP, preserve isolation in Permissions Policy and check cross-origin
resources and embedded documents against [the embedder policy](https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Cross-Origin-Embedder-Policy).
Test popup and sign-in flows without assuming a cross-origin opener.

Before transferring the visible canvas, check isolation, shared Wasm
memory, worker startup, canvas transfer support and WebGPU availability
on the worker. Confirm surface setup before accepting input. Report the
missing capability or deployment error in accessible HTML. On partial
startup, discard stale callbacks, release resources and use a fresh
canvas for an explicit retry. Handle device loss in a running session
separately.
The document remains readable without a running application.

## Optional site integration after Phase 6

For public application URLs, follow the
[search and discovery plan](web-search-discovery-plan.md). A site can
describe an application before the loader runs. Keep the application,
its accessible controls and the site's public description independent
of crawler behavior. The SDK itself needs no publishing service.
