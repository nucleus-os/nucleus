# NitroUI platform plan

Status: active. Phase 1 passed its structural [native UI checks](../../README.md#native-ui).
Phase 2 is in progress: Collider builds Nitro's core against its Hermes,
checked in every build and with a registry per runtime, Nitrogen generates
the `@Bitmeadow` interface, and `JavaScriptRuntime` runs upstream's suite
on both roles with its event loop on the main actor. The core specs and
the layout interface follow. Build the [Swift interaction reference](../../README.md#native-application-foundations)
alongside Phase 2. Phases 3 and 4 prove an installed application. Complete
[SDK Phases 1 through 3](nitro-ui-sdk-plan.md) before Phases 5 through 7,
which add networking, the dev server and applications that run without a
native build. [SDK Phases 4 through 8](nitro-ui-sdk-plan.md#phase-4--webgpu)
then supply those applications' native libraries. Phases 8 through 10
complete the desktop, add Worklets and qualify the full release build.
Follow the [cross-plan order](../../README.md#nitroui-sdk).
The [native framework](../native-framework-architecture.md) cutover
already retired React Native and its runtime dependencies. The
[Android port](../../platforms/android/android-render-stack-plan.md#deferred-nitroui-integration)
remains deferred.

The [desktop shell evaluation](../../desktop/shell/nitroui-shell-plan.md) consumes these
capabilities after release compilation and SDK bundling qualify. Keep
shell roles and service privileges out of the shared application runtime.
The compositor has no dependency on NitroUI or Hermes.

Follow [native integration](nitro-ui-native-integration-plan.md) for
ownership and embedding and [upstream compatibility](nitro-ui-upstream-compatibility-plan.md)
for the pin, conformance suite and extension policy. Their gates land
inside the phases below.

## Invariant

Bitmeadow is a [NitroUI](https://github.com/margelo/nitro-ui) platform.
Run the same TypeScript application, React reconciler and mutation
renderer on installed hosts and the [Web](#web-host). Share Nitro
specifications, Swift control implementations and behavioral tests.
React updates the one BitmeadowUI hierarchy directly. No React Native,
shadow tree or second widget implementation is required.

Installed hosts use Hermes and Nitro through JSI. The Web uses the
browser's JavaScript engine and generated bindings to Swift in Wasm.
Phases 1 through 10 and the runtime requirements below apply to installed
hosts. The Web host has separate delivery checks.

- **An application needs no native code.** One that declares no Nitro
  module or view of its own is TypeScript and assets. A host that links the
  platform loads it at run time: from a dev server while it is edited, and
  from a bundle directory once it is installed. Nothing is compiled for the
  destination to run it or to change it. It reaches only the native classes
  its host linked.

- **React runs on the main actor.** NitroUI's renderer is a mutation-mode
  React reconciler whose host instances are Nitro hybrid views. A React
  commit creates, updates, and reorders BitmeadowUI views in the same turn,
  and a gesture recognizer calls its JavaScript callback synchronously. An
  application's main runtime is one Hermes runtime whose event loop is the
  main actor's. Roots sharing that actor share its stalls. Give applications
  that require independent failure recovery separate processes. A runtime
  registry alone cannot isolate them.
- **One native hierarchy per connected root.** The root owns retained
  state for its views. A hybrid host instance borrows a checked identity
  for its view. An embedded Swift or React subtree joins the same
  layout. Detached portals and separately hosted surfaces can solve
  independently. Match upstream frames under equivalent constraints.
- **Bindings.** Nitro binds hybrid objects, services and native views.
  Generated layout FFI calls the provider through checked host handles.
  Build Nitro from `bitmeadowhq/nitro`. Each hybrid API has a Nitro
  spec with a `@Bitmeadow` implementation in Swift or C++ for macOS and
  Linux. Give each runtime its own registry and dispatcher.
- **NitroUI's specs, Bitmeadow's implementations.** `bitmeadowhq/nitro-ui`
  forks NitroUI to add `@Bitmeadow` to its specs and the `bitmeadow` platform to
  its bundler and CLI. Keep upstream JavaScript except for the reviewed
  host hooks for native hierarchy mutation, layout and root disposal.
  Implement Swift specs beside BitmeadowUI in the `nitro-ui/` workspace.
  Separate common semantics, optional desktop capabilities and Bitmeadow
  services according to the compatibility plan.
- **Forks track upstream.** Each fork carries its Bitmeadow changes as commits
  on the upstream release it adopts and rebases them when that release
  moves. The changes stay in the fork. The Nitro fork
  follows the `nitro-core` revision NitroUI pins, so NitroUI's generated code
  and the fork's runtime always match.
- **The JavaScript environment is NitroUI's.** Bitmeadow implements NitroUI's
  runtime globals (`console`, `performance`, timers, animation frames,
  microtasks, `URL`, `fetch`, `AbortController`, `Headers`, and
  `ReadableStream`) and `nitro-networking`'s `WebSocket`, and installs no
  other web API. Animation frames follow BitmeadowUI's frame callbacks for the
  window.
- **Native JavaScript off the main actor runs in Worklets runtimes.**
  `react-native-worklets` runs on the Bitmeadow host without React Native:
  worker runtimes for TypeScript computation, and runtimes bound to a
  thread their creator drains, such as an engine's render thread. Nitro
  installs into each.
- **Release builds compile the framework.** As NitroUI's do, release builds
  compile React, its reconciler and NitroUI's renderer with Static Hermes
  for the destination and load the application's own code as Hermes bytecode.
  Development builds load from NitroUI's dev server with Fast Refresh.
- **Development builds carry an inspector.** Hermes is built with its
  debugger in development builds, and every runtime is a Chrome DevTools
  Protocol target. On native hosts a breakpoint stops only JavaScript:
  a paused main runtime runs a nested loop on the main actor that serves the
  inspector, keeps windows presenting and resizing, and delivers input to
  native views, and it queues input for NitroUI views and every task bound for
  JavaScript until it resumes. Release builds carry no inspector.

## Decisions

- **NitroUI replaces React Native.** React Native's Fabric renders into a
  shadow tree, diffs it, and mounts through a host view tree from a separate
  JavaScript thread. On Bitmeadow it also brought Yoga beside BitmeadowUI's
  layout, TurboModules beside Nitro, and Reanimated beside BitmeadowUI's
  animation. NitroUI's renderer mutates BitmeadowUI views directly during
  commit. The host schedules presentation. On native hosts, animations
  and momentum scrolling run on the render executor
  under the [presentation rules](../../architecture/bitmeadow-runtime-architecture.md#rendering-and-presentation)
  and keep moving while React renders on the main actor.
- **BitmeadowUI owns the view hierarchy.** Its [layout solver](../ui/bitmeadow-ui-api-contract.md#layout-model)
  uses native child order, control measurements and baselines.
  NitroUI selects a [provider](https://github.com/margelo/nitro-ui/blob/069a53a5bb62a13b3ad681419e7ad5a87550131a/packages/nitro-ui-layout/README.md)
  at build time. On Bitmeadow the provider adapts the generated interface
  to those same views. Compare shared behavior with NitroUI's default
  Starlight provider in a separate validation executable. Route each
  mutation through BitmeadowUI once.
- **Native input waits for the main actor.** AppKit delivers events only
  on the main thread. Native input reaches views through the main actor. A
  long main-actor task delays new input but not the animations and momentum
  already moving. React work that may run long renders in a transition,
  which React can time-slice. Measure synchronous commits, callbacks and
  microtask checkpoints separately. Transitions cannot interrupt them.
- **Bundling is NitroUI's.** NitroUI's Rolldown bundler, with the React
  Compiler and Fast Refresh, runs on Bun. Worklets' Babel plugin runs as a
  Rolldown plugin through NitroUI's bundler plugin list.

## Web host

Run the application, React and NitroUI's renderer in the browser's
JavaScript engine. Generate the browser class registry and calls into
Swift/Wasm from the shared Nitro specs and layout declarations. Resolve
the renderer's existing class lookups in each application. Supply the
browser bootstrap before importing the renderer. Report missing bindings
before mounting. Keep control behavior, layout and drawing on the
same Swift path as a Swift-authored root.

Start with direct synchronous calls. Preserve identity, property resets,
child order, read-after-write behavior and synchronous event decisions.
Resolve opaque handles against the live owner and generation. Release
listeners and invalidate handles on detach. Follow the [Web host rules](../../platforms/web/bitmeadow-web-platform-plan.md#swift-and-javascript)
for reentry, string conversion and memory growth. Avoid reading a string
back across the boundary when JavaScript already owns the current value.
Combine writes only where a measured cost warrants it and no intervening
read or callback can observe a different state.

The browser owns the event loop, microtasks and debugger. Run React,
generated bindings and Swift UI on the document thread. Use the same
[render worker](../../graphics/rendering-architecture.md#browser-execution)
as Swift-only applications. Keep synchronous calls within the UI turn
and return control without waiting for graphics or nesting an event loop.
Leave timers, networking, text composition and accessibility with the Web
adapters. Run the [Web SDK checks](nitro-ui-sdk-plan.md#optional-web-delivery)
before claiming support.

### Why use the browser engine

Embedding Hermes in Wasm would let the Web reuse the installed runtime
and JSI bindings. We chose a generated Web adapter because the browser
engine ran React faster even with thousands of synchronous calls into
Swift. Maintain one Web implementation and test the shared contract
across engines.

On 28 December 2026 both paths ran React 19.3.0, NitroUI renderer
0.6.1 and the same Swift object code in Wasm. The Hermes build linked
JSI and the Static Hermes framework into that module and loaded app
bytecode at the [selected pin](nitro-ui-upstream-compatibility-plan.md#phase-1--reproduce-the-dependency-set).
Times are median warm updates in milliseconds across ten matched pairs
of fresh processes per browser on Linux with a Core i9-13900KF.

| 1,000 rows | Chrome 159 JS | Chrome Hermes/Wasm | Firefox 162 JS | Firefox Hermes/Wasm |
| --- | ---: | ---: | ---: | ---: |
| Numeric update | 0.280 | 3.226 | 0.440 | 4.070 |
| Seven properties including a Unicode title, frame and insets | 1.049 | 6.063 | 1.280 | 6.895 |
| Same update with synchronous amount and title reads | 1.680 | 6.943 | 1.580 | 7.490 |
| Seven properties combined per row | 1.066 | 6.059 | 1.240 | 6.515 |

In a second ten pairs per browser, the seven-property update took
0.393 ms longer in Chrome and 0.320 ms longer in Firefox than with an
equivalent JS-only store. Reading back each amount and title raised
those paired median differences to 0.926 and 0.570 ms. The measurements
include data conversion, allocation and storage.

An untimed Chrome check counted 8,001 calls for separate writes and
1,001 for combined writes. Combining them changed median browser time
little but lowered the median within-run 95th percentile from 1.50 to
1.32 ms in Chrome and 2.33 to 1.34 ms in Firefox. Check both typical
and slow commits before choosing a more complex binding.

The trial used experimental generated wrappers, retained Swift objects,
a simple vertical pass and synchronous callbacks in headless browsers.
It establishes CPU costs for that fixture. Real BitmeadowUI controls,
input, accessibility, isolation and frame delivery remain unqualified.
Revisit the engine choice only if an integrated consumer demonstrates
a material compatibility or performance problem attributable to the
execution path. Compare alternatives under the same host constraints.

## Phase 1 — Lay out BitmeadowUI in Swift

The [upstream compatibility selection](nitro-ui-upstream-compatibility-plan.md)
and [native layout Phase 1](../ui/native-layout-plan.md) established
the source pin, generated bindings and layout controls. Native layout
Phase 2 verified the solver and the owned tree as independent products
of one package. Native layout Phase 3 implemented flex, grid and positioning
and [measured both storage paths](../ui/native-layout-qualification.md#swift-solver-targets).
Native layout Phase 4 moved BitmeadowUI, the shell and SDK consumers to
styled views and retired the standalone layout products.
[Native integration Phase 1](nitro-ui-native-integration-plan.md)
passed its Swift ownership checks. Keep the [layout measurements](../ui/native-layout-qualification.md#layout-performance)
as the control for the provider. The [Swift display repeat](../ui/native-layout-qualification.md#retained-frame-results)
bounded preparation and drawing as the unrelated grid grew on both
hosts. The
[two-output check](../../graphics/native-render-qualification.md#output-demand)
found no repaint wake, unchanged frame or presentation on the neighbor.
Use the [native frame measurements](../ui/native-layout-qualification.md#native-frame-headroom)
to separate host cost from added runtime work. The structural result
alone sets no latency allowance for React.

**Gate.** Pass the native layout and ownership checks and the
[mutation to presentation check](../ui/native-layout-qualification.md#mutation-to-presentation)
on macOS and Linux. Preserve the Linux shell panel comparisons and
portable Swift browser checks. The application and shell remain usable
without a JavaScript runtime. The later shell authoring decision has
no bearing on this gate.

## Phase 2 — Run Nitro and the NitroUI runtime on Bitmeadow

- **Hermes.** Hermes `static_h` at NitroUI's pin comes from the
  [Hermes runtime plan](hermes-runtime-plan.md): one Collider product per
  role and flavor. Only development includes the debugger. Verify both
  against the same release-built `hermesc` and `shermes`.
- **Nitro.** `bitmeadowhq/nitro` makes Nitro's Swift and C++ core build on
  Linux: `Darwin` imports become platform conditionals, SimdUTF builds for
  Linux x86_64, and the flags that reach `unsafeFlags` become declarations
  SwiftPM accepts. The Apple sources serve both roles. On Linux their C++
  reads libdispatch's header and `<swift/bridging>` from the Swift
  toolchain, and the main-queue dispatcher relies on the host draining
  libdispatch's main queue, as Bitmeadow's reactor does. `nitro-core` gains
  `@Bitmeadow`, taking `swift` or `c++`, and Nitrogen generates each spec's
  Bitmeadow interface: Swift protocols bridged as on Apple, compiled for
  macOS and Linux.
- **64-bit integers.** `int64_t` is `long` on Linux and `long long` on
  Apple, and Swift's two directions treat `long` differently. The C++
  header Swift generates ties `Int64` to `int64_t` on both roles, so Swift
  values held in C++, such as `swift::Array<int64_t>`, keep that spelling.
  A C++ template Swift imports goes the other way: there Swift reads `long`
  as `Int`, so upstream's generated Swift fits Apple alone. No C++ type
  changes, because a promise or callback respelled for Swift would no
  longer be the type the C++ spec passes. Generated Swift converts a
  64-bit integer at each crossing instead, and names the template's own
  type, `CxxInt64` or `CxxUInt64`, where it declares a closure a template
  calls. The conversion does nothing where both sides have one type, so
  one generated output serves both roles.
- **Metadata accessors.** Upstream renames the Swift metadata accessors
  that C++ calls, because Apple's partial link makes them local. The
  renaming applies to Apple platforms only: on Linux C++ in the same image
  links to the accessors as Swift emits them.
- **Layout FFI.** Complete [native layout Phase 5](../ui/native-layout-plan.md)
  with native integration Phase 2. Generate the checked adapter, compare
  it with the reference provider and test runtime isolation before the
  renderer uses the interface.
- **Registries.** `HybridClassRegistry` is a value its host builds:
  generated registration returns its classes as a table, and installing
  Nitro takes the runtime's registry beside its dispatcher.
  `NitroModulesProxy` reads only that registry, so a runtime creates by name
  only the classes its host gave it. The registry is also the transfer
  contract. An object becomes a JavaScript object in a runtime only if that
  runtime's registry registers its class or allows its transfer, whichever
  runtime created it and whoever still holds it. Upstream's Apple and
  Android platforms keep registering at load time into one process-wide
  registry, which only a runtime installed without a registry reads.
  Bitmeadow's generated code never fills it.
- **Checked calls.** The fork checks what JavaScript passes in every build.
  Upstream checks only in a debug build: its release build reads a receiver
  or an argument of the wrong type as the type a method expects, so
  JavaScript can crash its host. A host runs applications it did not write
  in its own process, so a wrong value throws instead. The fork's header
  decides, and no build's `DEBUG` or `NDEBUG` changes it, so every module
  that reads Nitro's headers agrees.
- **Runtime.** `JavaScriptRuntime` owns one Hermes runtime and its thread's
  event loop: tasks run in order, microtasks drain after each task, timers
  fire, and animation-frame callbacks run from BitmeadowUI's frame callbacks.
  It installs Nitro with the runtime's dispatcher and registry. The main
  runtime's loop is the main actor's. Bind queued work to its runtime
  lifetime. Stop admission, cancel pending work and invalidate external
  callbacks before disposal. Exercise replacement with pending tasks.
- **Core specs.** `nitro-ui-core`'s timers, animation frames, logger,
  performance, platform, and URL specs gain `@Bitmeadow` implementations; URL
  uses NitroUI's shared C++ over Ada. `Platform.OS` reports `macos` or
  `linux`.

Gate: on macOS and Linux x86_64, Nitro's standalone TypeScript suite passes
in a `JavaScriptRuntime` against its C++ test objects and `@Bitmeadow` Swift
test objects; timers, microtasks, and animation frames run in the order the
HTML event loop specifies; a runtime whose registry omits a class fails to
look it up exactly as for an unregistered name, while an object of that class
explicitly approved for transfer works there. Reject a UI-owned instance
passed to a worker even if its creator retained the wrapper.

In progress. The fork's `bitmeadow` branch carries eleven commits over
NitroUI's pin. With the first seven upstream's standalone suite, 1,676
cases in 11 suites, passes on the workstation and the Mac Studio from one
generated output, against C++ and Swift test objects and the Hermes trees.
That run used a SwiftPM runner outside the repository and upstream's Apple
interface. The eighth commit makes the registry a value and a runtime's
limit.

The ninth adds `@Bitmeadow`. A spec and each reference to a HybridObject
carry the platform they are generated for, so one set of Swift generators
serves Apple and Bitmeadow. The fixtures' Bitmeadow output under
`nitrogen/generated/bitmeadow` differs from their Apple output only in
registration: `getHybridClasses()` returns the module's table, and no
Objective-C class registers at load time. The tenth checks calls in every
build.

Collider builds the fork from the `third-party/nitro` gitlink: the C++
core inside the `BitmeadowHermes` library, the Swift module with its C++
bridge in one library beside it, and SimdUTF. It builds the fork's two
test modules from their Bitmeadow output, each as one library, and bundles
upstream's tests with the fork's bundler on a pinned Bun and the packages
the fork's lockfile pins.

`JavaScriptRuntime` holds one Hermes runtime with Nitro installed and its
event loop, in the `javascript` domain. A C++ core keeps the loop: tasks
in the order queued, from any thread; timers ordered by deadline and then
by arming, each a task once due, a repeating one keeping its period;
animation-frame callbacks in the order requested, run when the host
delivers a frame; and a microtask checkpoint when the outermost entry into
JavaScript returns, which runs until the queue is empty and reports a job
that throws without stopping the rest. Nitro's dispatcher is the loop, so
a native callback enters JavaScript as a task does. A task or frame that
arrives while JavaScript is on the stack waits for it to return. The
runtime belongs to the thread that created it and aborts when another uses
it, when it closes while JavaScript runs, or when it is released unclosed.
Closing drops the tasks, timers and frame callbacks still waiting, then
destroys Hermes; work queued afterwards is refused. A driver supplies the
clock and hears of a queued task, an earlier timer deadline and a frame's
first request. The main actor's driver runs each task as one main-actor
job, so native work takes its turn between tasks, and sleeps until the
earliest deadline. On Linux it needs the main run loop, which keeps the
main actor on the main thread. `JavaScriptRuntimeTests` checks that order
with a stepped clock and the main actor's driver, and replacement with
work pending, on both roles.

`NitroUpstreamTests` runs the bundle in the main actor's runtime, whose
registry holds the two modules' tables and nothing process-wide: every
case of the 11 suites passes on both roles, in every configuration, since
no build is unchecked. That run found that a registry refused an
implementation that extends the class its module registers, as upstream's
C++ test object does. The eleventh fork commit admits the classes that
extend a registered or transferable class, and the built-in types as
themselves only. `NitroRuntimeTests` checks the registry half of the gate
with hand-written C++ classes: a runtime creates a registered class by
name, fails to look up a class its registry omits exactly as an unknown
name, refuses an object of that class that another runtime created and
still holds, and accepts it once the class is allowed for transfer.

The core specs follow: they give JavaScript `setTimeout` and
`requestAnimationFrame` over the runtime's timers and frames, and the
gate's event-loop order is then checked from JavaScript. Phase 3 answers a
frame request from BitmeadowUI's frame callbacks. Nothing yet limits how
long a script runs. A module's class table reaches Swift as a C++ value;
its Swift form lands with the SDK's export of the runtime.

A checked build also logs each runtime's caches, dispatcher and
prototypes as they are created, to standard error on Linux and the unified
log on macOS. Decide what a shipped host logs with the core specs' logger.
The cost of the checks on a call is unmeasured.

## Phase 3 — Render NitroUI views with BitmeadowUI

Use the [Swift reference](../../README.md#native-application-foundations)
after macOS host Phase 7 and Linux host Phase 2. Start with one native
window and the first edit, save and reopen in the
[editable list](nitro-ui-native-qualification.md#one-application).
Use the actual mutation renderer, generated bindings and a typed Swift
module. Verify errors, cancellation and disposal in this first application.
Extend it as the following controls land.

- **Fork.** NitroUI's renderer specs gain `@Bitmeadow`. Its bundler gains the
  `bitmeadow` platform, which libraries reach through the `nitro-ui` export
  condition as on iOS and Android. Its CLI gains the `bitmeadow` platform,
  which builds the application's `bitmeadow/` Swift package and launches it as
  `ios` drives Xcode.
- **Views.** `Application` and `WindowScene` map to the BitmeadowUI application
  and its scenes; `Window` and `ViewController` to a BitmeadowUI window and its
  root view; `View` and `ContainerView` to `View`; `Label` to BitmeadowUI's
  text; `ScrollView` and `ScrollViewContent` to `ScrollView`; `ListView` to
  `ListView` with its cell reuse; `ImageView`, `Image`, and `ImageLoader` to
  BitmeadowUI's image pipeline; `TextInput` to `TextField` and `TextView` over
  the host's text input; and `MaskedView`, `Screen`, `Appearance`, `Fonts`,
  and `Keyboard`, whose inset is zero for a hardware keyboard.
- **Layout.** Route child mutations through BitmeadowUI once. Adapt the
  host configuration to avoid repeating them through layout FFI. Test
  speculative creation, reordering, hide, detach and stale callbacks.
- **Windows.** Keep `registerApp` for ordinary scenes. Use disposable
  `renderRoot` registrations for native containers, including multiple
  roots on one runtime. Run native integration Phase 3, then complete
  [native layout Phase 6](../ui/native-layout-plan.md) with upstream
  compatibility Phase 2 before accepting the renderer.

Gate: on macOS and Linux x86_64, NitroUI's renderer tests pass in a Bitmeadow
application through `nitro-ui-harness`, which the fork extends to the
`bitmeadow` platform; a counter, image, input, list, and text application mount,
update, and unmount; a
10,000-row list scrolls with bounded visible and prefetched cells; a text input
edits through an input method; a prop update reaches the first eligible scene revision after its
commit, with no partial frame.

## Phase 4 — Qualify an interactive native application

Complete [native integration Phase 4](nitro-ui-native-integration-plan.md#phase-4--prove-interaction-and-collection-parity)
using [desktop foundations](../ui/bitmeadow-ui-desktop-foundations-plan.md)
Phases 1 through 3. Keep hardware-dependent input discoverable.

- **Pointer.** Support mouse buttons, hover, wheel and trackpad scroll
  phases. Use the native hit target and scroll owner.
- **Keys and focus.** Bind focusable views, tab order, focus and blur.
  Deliver unbound keys with key, physical code and modifiers after native
  composition and keymap handling. Invoke commands through the responder
  chain from shortcuts and native Edit menu items.
- **Accessibility.** Map labels, roles, values, states, actions and hidden
  content to the BitmeadowUI accessibility tree. Keep common semantics in
  the shared spec. Check host projection and actions during row reuse.

- **Recognizers.** NitroUI's tap, pan, and long-press recognizers are
  BitmeadowUI gesture recognizers, resolved by BitmeadowUI's rules.
  `gestureRecognizerShouldBegin` runs synchronously when BitmeadowUI asks
  whether the recognizer may begin, and callbacks receive the recognizer and
  its view.
- **Desktop gestures.** The fork adds pinch, rotation, and hover recognizers
  and the simultaneous and require-to-fail relations to NitroUI's specs.
  Pinch and rotation take trackpad gestures or two touches, and a pan can
  take trackpad scrolling.
- **Animators.** `animate` and `animateSpring` open a BitmeadowUI animation
  transaction in which property changes animate, and `Animator` starts,
  pauses, and stops it. BitmeadowUI evaluates animations wherever it presents
  them, on the render executor.
  User and React callbacks stay on their UI owner. Deliver completion for
  the presented revision once, even if React replaces the view meanwhile.
- **Presentation relationships.** Bind the [native presentation graph](../../architecture/bitmeadow-runtime-architecture.md#rendering-and-presentation)
  through typed properties, commands and terminal events. Exercise a shared
  progress value driving geometry, opacity and material strength. Establish
  gesture authority on the UI actor before delegating a bounded property.
  Revoke on cancellation or unmount. Keep JavaScript out of per-sample
  evaluation. Preserve the final semantic event through coalescing.

Compare an independent Swift and NitroUI control under a 500 ms UI stall.
Verify an admitted drag and spring continue within prepared coverage with
no per-frame React commit. A new recognizer decision waits for its owner.
Reverse motion and replace the target during delivery. Require one terminal
result and no mutation of a recycled view.

### Release execution

Use NitroUI's `--static-framework-output` with the pinned `shermes` to
compile React, the reconciler, renderer and imported framework packages
to C. Compile that C for the destination. Load the application's separate
`hermesc` bytecode. Keep source maps and native symbols for diagnostics.
Verify compatible generated FFI and package inputs before execution.
Check that a release error maps to its TypeScript line and the executable
contains no inspector. The SDK plugin consumes this same recipe.

**Gate.** On macOS and Linux x86_64, exercise mouse, trackpad and touch
recognition. A veto lets an enclosing scroll view take the drag. A single
tap waits for a required double tap to fail. A spring settles and reports
completion. Stopping leaves the view where it was. Record physical device
coverage separately from injected input.

Pass the [native comparison](nitro-ui-native-qualification.md), including
the independent process failure and release budgets. Run the
[upgrade checks](nitro-ui-upstream-compatibility-plan.md#phase-3--qualify-upgrades-before-adoption)
for the packages in use. Then qualify [core SDK delivery](nitro-ui-sdk-plan.md#phase-1--export-the-nitroui-platform).

## Phase 5 — Fetch and open WebSockets

After core SDK delivery. The dev server of Phase 6 connects over this
transport, and applications load their assets through it.

`nitro-networking` runs on Bitmeadow unchanged in its JavaScript and its Swift:
its Apple implementation over `URLSession` serves macOS, and the same
implementation serves Linux over swift-corelibs-foundation's
`FoundationNetworking`, whose `URLSession` runs on the system's libcurl, so
TLS, HTTP/2, and certificate trust stay the operating system's. Where
`FoundationNetworking` lacks behavior the package relies on, such as
WebSocket tasks, the Linux transport calls libcurl's own API behind the same
Swift types; the gap and its replacement are recorded beside the
implementation. Callbacks reach JavaScript only through the runtime's
dispatcher, and the package's tests run on both platforms.

Gate: `nitro-networking`'s tests pass through `fetch` and `WebSocket` on
macOS and Linux x86_64 against local HTTP, HTTPS, and WebSocket fixtures,
including redirects that drop `Authorization` and `Cookie` across origins,
cookies, cancellation mid-body, streamed bodies with back pressure, malformed
peers, and teardown with requests and sockets in flight.

## Phase 6 — Develop against the dev server

- **Dev server.** NitroUI's dev server serves `bitmeadow` builds, and Fast
  Refresh applies edits while keeping component state.
- **Development UI.** `nitro-ui-dev`'s specs gain `@Bitmeadow` implementations
  over BitmeadowUI: the developer menu, opened by a command with a default key
  binding; the error sheet with symbolicated stacks and source excerpts;
  toasts; reload; and the launcher that picks a dev server.
- **Inspector.** Every runtime registers as a Chrome DevTools Protocol target
  through Hermes's CDP agent, and the application connects out to the dev
  server over one WebSocket that carries every target's sessions; the
  application embeds no server. The dev server's inspector proxy lists the
  targets through the DevTools discovery endpoints (`/json/list` and
  `/json/version`) and serves several sessions to a target at once, so
  Chrome DevTools, `js-debug` and independent inspector clients
  attach side by side.
- **Pausing.** A paused main runtime runs the nested loop of the invariant.
- **React DevTools.** The renderer registers with
  `__REACT_DEVTOOLS_GLOBAL_HOOK__`, and `react-devtools-core`'s backend runs
  in the main runtime of development builds and connects to a frontend over
  its WebSocket: the standalone React DevTools, or the engine developer
  tools' client when the engine editor hosts the application.

Gate: on macOS and Linux x86_64, a Fast Refresh edit keeps a counter's state;
a thrown error shows its TypeScript source line in the error sheet; `js-debug`
stops at a breakpoint in a press handler and steps, while the window keeps
presenting and resizing and the click that arrived during the pause is
delivered after resuming; Chrome DevTools and `js-debug` attach to one target
at once; the standalone React DevTools shows the component tree and its
props.

## Phase 7 — Run applications without a native build

An application with no native code of its own is a `package.json`,
TypeScript and assets. It has no `bitmeadow/` project. Every later library
phase qualifies with such an application, so the libraries it can use are
the ones its host links.

- **Sources chosen at run time.** `BitmeadowNitroUI`'s bundle source takes a
  dev server's address or a bundle directory after launch, for an application
  the host was not built with. Each application loads into a runtime of its
  own, which the host disposes and replaces under Phase 2's rules.
- **Application host.** The SDK publishes an application host for macOS
  arm64 and Linux x86_64: an executable built from the public products
  alone that links every supported package's native classes. The fork's CLI
  launches it for an application without a `bitmeadow/` project, as it
  builds the Swift package of one that has it. A Swift application that
  runs other applications uses the same public interface.
- **While it is edited.** The development host loads from the dev server of
  Phase 6, with Fast Refresh, the error sheet and the inspector. An edit
  that Fast Refresh cannot apply replaces the runtime.
- **Once it is installed.** `nitro-ui bundle --platform bitmeadow` writes a
  bundle directory: the application's bytecode from the SDK's `hermesc`, its
  assets and a manifest of the package versions it was bundled against. The
  release host links the framework that [release execution](#release-execution)
  compiles, once, for the supported package set, and loads each
  application's bytecode beside it. It carries no inspector.
- **Native classes.** An application reaches only the classes its host
  registered for its runtime. Before running any of its code the host
  reads the manifest and rejects a package whose native classes it lacks
  and a version that differs from the one it links, naming each.
- **Identity.** The application's identifier, declared in its
  `package.json`, scopes its support directory and stores.
- **Processes.** Roots in one process share its main actor, as the
  invariant says. The application host runs one application in each
  process. A host that presents several composes their surfaces itself.
- **Tools.** The dev server and the bundler run on Bun on the machine that
  edits the application. A machine that only runs bundled applications
  needs neither Bun nor a Swift toolchain.

Gate: on macOS and Linux x86_64, with no Swift package and no compiler run
for the destination, the application host runs the
[editable list](nitro-ui-native-qualification.md#one-application) from its
directory through the dev server, and a Fast Refresh edit keeps its state; an
edit Fast Refresh cannot apply replaces the runtime and leaves no task,
callback or view of the old one; the bundled application runs in the release
host with no dev server and no inspector; a bundle that imports a package
the host lacks and a bundle made against another version are each rejected
before their code runs, naming the package and both versions; a fixture host
loads two applications into separate runtimes, replaces one and leaves the
other's state and presentation intact; an application in a second process
keeps presenting when the first is killed. Record launch to first frame for
the bundled application beside the same application built with the
[bundling plugin](nitro-ui-sdk-plan.md#phase-2--bundle-in-the-consumers-build).

## Phase 8 — Complete the desktop

After desktop foundations Phases 4 and 5, extend the same controls and
packages. Use [Swift navigation Phase 5](../application-navigation-plan.md#phase-5--compose-and-restore-navigation)
for the navigation adapter. The application host links each package as it
lands.

- **Pointer.** Add cursor shape to NitroUI's `View`.
- **Commands and menus.** `@bitmeadow/menus` presents application menus and
  context menus through the commands of Phase 1 of the desktop foundations
  plan. An application menu item registers a command under a stable ID in
  the application's namespace, handled in JavaScript, so it appears in the
  palette and takes user bindings. A context menu presents command items and
  choice items, and resolves with the chosen choice's key.
- **Windows.** `@bitmeadow/window` opens, closes, zooms, and fullscreens
  windows through the desktop foundations window service, and each window an
  application opens is a scene its root callback fills.
- **Navigation.** `nitro-ui-navigation` maps stack, tab and split operations
  to [BitmeadowUI application navigation](../application-navigation-plan.md).
  Reuse its destination identities, transitions and native back handling.
  Keep a single committed path across Swift and JavaScript.
- **Platform services.** Appearance, clipboard, and opening URLs reach their
  BitmeadowUI services.

Gate: on macOS and Linux x86_64, a test application hovers, right-clicks for
a context menu whose choice resolves its promise, scrolls with a wheel and a
trackpad, moves focus with Tab and answers `KeyW` by its code on a French
layout, runs an application menu command from its key binding, opens a
second window and fullscreens it, navigates a stack and a tab navigator, and
exposes its views' labels and roles to the platform accessibility API.

## Phase 9 — Run JavaScript off the main actor with Worklets

- **Host.** `bitmeadowhq/react-native-worklets` adds an installation entry
  that needs no TurboModule and replaces the three React Native headers its
  C++ core includes (`CallInvoker`, `JSBigString`, and
  `react_native_assert`) with interfaces the host implements. The Bitmeadow
  host installs Worklets into the main runtime, and its Babel plugin runs as
  a Rolldown plugin. Its C++ core is a prebuilt task on both roles, with a
  consumer fixture that builds and runs against it.
- **Runtimes.** Applications create worker runtimes, each on a thread of its
  own, and runtimes bound to a queue their creator drains, as an engine's
  render thread does. Each is a `JavaScriptRuntime` with NitroUI's globals
  and is an inspector target.
- **Nitro.** Nitro installs into every Worklets runtime with that runtime's
  dispatcher and a registry limited to classes approved for that runtime, so promises and callbacks settle on the runtime that made
  the call. Nitro registers a serializer for hybrid objects with Worklets'
  custom serializables. Preserve native identity only for objects whose
  contract explicitly allows cross-runtime access. Exclude UI constructors
  from worker registries and reject capture of views, root registrations
  and layout handles before scheduling. Test both permitted transfer and
  controlled rejection. A `Sync` callback created in a Worklets runtime runs
  synchronously when native code calls it on that runtime's thread.
  Destroying a runtime releases the references native code holds into it,
  and a later call to one of its callbacks fails with an error naming it.
- **Libraries.** [Web Audio](nitro-ui-sdk-plan.md#phase-7--web-audio-through-nitro-audio-api)
  installs into a Worklets runtime with an audio host of its own, so a
  runtime on an engine's render thread plays beside the main runtime.

Gate: on macOS and Linux x86_64, a worker runtime computes a result while the
main actor keeps presenting; a shareable hybrid object created in the main runtime is
captured by a worklet, called in a runtime driven by its creator's queue, and
its promise settles there; a `Sync` callback from that runtime returns its
value to native code synchronously; a callback whose runtime was destroyed
fails with an error, not a crash; a Worklets runtime moves an audio panner
every frame while the main runtime's graph plays; `js-debug` stops at a
breakpoint in a worklet.

## Phase 10 — Qualify the full release build

Repeat [release execution](#release-execution) and the
[native comparison](nitro-ui-native-qualification.md) with the expanded
package set, in an application built with the plugin and in the release
application host. Complete the upstream upgrade rehearsal, including release
FFI generation and comparison against development behavior. Confirm that
applications using only the core packages retain their dependency graph.

**Gate.** On macOS and Linux x86_64 record launch to first frame for
the release list beside a bytecode-only benchmark control. Recheck
source maps, inspector exclusion and the core application's budgets
before [full external embedding](nitro-ui-sdk-plan.md#phase-9--the-external-sample).
