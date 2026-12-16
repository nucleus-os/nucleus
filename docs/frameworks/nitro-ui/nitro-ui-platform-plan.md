# NitroUI platform plan

Status: active. Start in the [SDK sequence](../../README.md#nitroui-sdk). Phase 3
follows Phase 7 of the [macOS Metal app host plan](../../platforms/macos/macos-metal-app-host-plan.md)
and Phase 2 of the [Linux application host plan](../../platforms/linux/linux-app-host-plan.md),
which supply text input. Phase 4 follows Phase 2 of the
[NucleusUI desktop foundations plan](../ui/nucleus-ui-desktop-foundations-plan.md),
and Phase 5 follows its Phases 4 and 5. Phase 10 is complete: React Native left
the repository ahead of the other phases, with the
[native framework](../native-framework-architecture.md) cutover.

This plan superseded the React Native platform and its plans, which were
deleted with its code. The [NitroUI SDK plan](nitro-ui-sdk-plan.md) publishes
what it builds.

The [desktop shell evaluation](../../desktop/shell/nitroui-shell-plan.md) consumes these
capabilities after release compilation and SDK bundling qualify. Keep
shell roles and service privileges out of the shared application runtime.
The compositor has no dependency on NitroUI or Hermes.

Follow [native integration](nitro-ui-native-integration-plan.md) for
ownership and embedding and [upstream compatibility](nitro-ui-upstream-compatibility-plan.md)
for the pin, conformance suite and extension policy. Their gates land
inside the phases below.

## Invariant

Nucleus is a [NitroUI](https://github.com/margelo/nitro-ui) platform. A
NitroUI application, the same TypeScript that runs on NitroUI's iOS and
Android platforms, runs on Nucleus with React updating NucleusUI views
directly through Nitro. No React Native, shadow tree, or second view
hierarchy exists.

- **React runs on the main actor.** NitroUI's renderer is a mutation-mode
  React reconciler whose host instances are Nitro hybrid views. A React
  commit creates, updates, and reorders NucleusUI views in the same turn,
  and a gesture recognizer calls its JavaScript callback synchronously. An
  application's main runtime is one Hermes runtime whose event loop is the
  main actor's.
- **One native hierarchy per connected root.** NucleusUI owns each
  participating view and its Starlight node. A hybrid host instance
  borrows the node. An embedded Swift or React subtree joins the same
  layout. Detached portals and separately hosted surfaces can solve
  independently. Match upstream frames under equivalent constraints.
- **Bindings.** Nitro binds hybrid objects, services and native views.
  Generated layout FFI calls the provider through checked host handles.
  Build Nitro from `nucleus-os/nitro`. Each hybrid API has a Nitro
  spec with a `@Nucleus` implementation in Swift or C++ for macOS and
  Linux. Give each runtime its own registry and dispatcher.
- **NitroUI's specs, Nucleus's implementations.** `nucleus-os/nitro-ui`
  forks NitroUI to add `@Nucleus` to its specs and the `nucleus` platform to
  its bundler and CLI. Keep upstream JavaScript except for the reviewed
  host hooks for native hierarchy mutation, layout and root disposal.
  Implement Swift specs beside NucleusUI in the `nitro-ui/` workspace.
  Separate common semantics, optional desktop capabilities and Nucleus
  services according to the compatibility plan.
- **Forks track upstream.** Each fork carries its Nucleus changes as commits
  on the upstream release it adopts and offers them upstream. The Nitro fork
  follows the `nitro-core` revision NitroUI pins, so NitroUI's generated code
  and the fork's runtime always match.
- **The JavaScript environment is NitroUI's.** Nucleus implements NitroUI's
  runtime globals (`console`, `performance`, timers, animation frames,
  microtasks, `URL`, `fetch`, `AbortController`, `Headers`, and
  `ReadableStream`) and `nitro-networking`'s `WebSocket`, and installs no
  other web API. Animation frames follow NucleusUI's frame callbacks for the
  window.
- **JavaScript off the main actor runs in Worklets runtimes.**
  `react-native-worklets` runs on the Nucleus host without React Native:
  worker runtimes for TypeScript computation, and runtimes bound to a
  thread their creator drains, such as an engine's render thread. Nitro
  installs into each.
- **Release builds compile the framework.** As NitroUI's do, release builds
  compile React, its reconciler, and NitroUI's renderer to native code with
  Static Hermes, and load the application's own code as Hermes bytecode.
  Development builds load from NitroUI's dev server with Fast Refresh.
- **Development builds carry an inspector.** Hermes is built with its
  debugger in development builds, and every runtime is a Chrome DevTools
  Protocol target. A runtime paused at a breakpoint stops only JavaScript:
  a paused main runtime runs a nested loop on the main actor that serves the
  inspector, keeps windows presenting and resizing, and delivers input to
  native views, and it queues input for NitroUI views and every task bound for
  JavaScript until it resumes. Release builds carry no inspector.

## Decisions

- **NitroUI replaces React Native.** React Native's Fabric renders into a
  shadow tree, diffs it, and mounts through a host view tree from a separate
  JavaScript thread. On Nucleus it also brought Yoga beside NucleusUI's
  layout, TurboModules beside Nitro, and Reanimated beside NucleusUI's
  animation. NitroUI's renderer calls native views directly, so an update
  reaches the screen in the frame that commits it, one copy of the UI
  exists, and the framework compiles ahead of time. Nucleus owns its
  renderer, so animations and momentum scrolling run on the render executor
  (Phase 5 of the
  [render concurrency plan](../../graphics/render-concurrency-and-presentation-pipeline-plan.md))
  and keep moving while React renders on the main actor.
- **Starlight is NucleusUI's layout.** Two layout engines in one window would
  lay out the same flex style two ways. Starlight is NitroUI's default
  provider, measured faster than Yoga on incremental updates, and carries
  grid, linear, and relative algorithms beside flexbox. NucleusUI reaches it
  through NitroUI's C provider contract rather than Starlight's C++ classes,
  exactly as NitroUI does. The provider owns the behavior that keeps frames
  equal to NitroUI's: Starlight's quirks configuration and default style,
  frame delivery along dirty paths, scroll content fitting, intrinsic portal
  roots, and solve skipping. Starlight's classes are Lynx renderer internals:
  Swift imports `LayoutObject` as a copyable value although its tree links
  are raw pointers, and as a reference type it can neither be constructed
  nor passed where its `ContainerNode` base is expected, so binding them
  would rebuild the provider as shims. Swift reaches the contract through a
  `LayoutNode` that owns its node and exposes typed style properties. The
  contract gains `display` and grid tracks, in the provider's C++ and
  offered upstream, because NucleusUI's grids need them.
- **Input waits for the main actor.** AppKit delivers events only on the main
  thread, so on every host input reaches views through the main actor. A
  long main-actor task delays new input but not the animations and momentum
  already moving. React work that may run long renders in a transition,
  which React can time-slice. Measure synchronous commits, callbacks and
  microtask checkpoints separately. Transitions cannot interrupt them.
- **Bundling is NitroUI's.** NitroUI's Rolldown bundler, with the React
  Compiler and Fast Refresh, runs on Bun. Worklets' Babel plugin runs as a
  Rolldown plugin through NitroUI's bundler plugin list.

## Phase 1 — Lay out NucleusUI with Starlight

- **Build.** NitroUI's `nitro-ui-layout` and `nitro-ui-layout-starlight`
  packages, Lynx Starlight at NitroUI's pin, build from source for macOS and
  Linux, and Starlight reaches protected main as a prebuilt task, keyed and
  published like [Skia's](../../collider/collider-architecture.md#skia-build-configurations).
  A consumer fixture builds and runs against it on both roles, and
  rebuilding it reproduces its digests.
- **Nodes.** Each participating NucleusUI view owns one node. Apply
  [native Phase 1](nitro-ui-native-integration-plan.md) to child mutations,
  intrinsic invalidation and node destruction. Its style reaches the node
  through the provider contract, including display, direction,
  wrap, justification, alignment, gaps, grid tracks and placement, position
  and insets, margins, padding, borders, sizes with their minimums and
  maximums, aspect ratio, and overflow. `measure(_:)` becomes the node's
  measure callback, so labels, images, and controls report their intrinsic
  sizes.
- **Passes.** A window's layout pass solves its root and applies frames along
  dirty paths. A view that places its children itself keeps doing so: a
  scroll view's content offset, a list's virtualized rows, and a custom
  `layoutSubviews`.
- **One model.** `FlexView`, `StackView`, `Spacer`, `FlexibleLayoutResolver`,
  and `GridView`'s track layout are deleted. Any view is a flex or grid
  container by its style, and every caller, the shell's included, moves to
  styles. `StackView`'s arranged-subview removal and reflow transitions
  become layout animations: a frame that a layout pass changes inside an
  animation transaction animates from its previous value.
- **Grid.** The provider contract gains `display` (flex, grid, or none) and
  grid tracks and placement over Starlight's grid algorithm, offered to
  NitroUI.

Gate: on macOS and Linux x86_64, NucleusUI's layout and view tests pass
against Starlight's frames, and the shell's panels lay out as before;
NitroUI's provider checks pass (a measured text node, a child insertion and
removal, one leaf's change, an intrinsically sized portal, and frames and
insets after a padding change); changing one leaf's width in a 5,461-view
tree solves only its dirty path, timed in the render benchmarks.

## Phase 2 — Run Nitro and the NitroUI runtime on Nucleus

- **Hermes.** Hermes `static_h` at NitroUI's pin comes from the
  [Hermes runtime plan](hermes-runtime-plan.md): one Collider product per
  role and flavor, release and development with the debugger, each with its
  two compilers, `hermesc` and `shermes`, from the same build.
- **Nitro.** `nucleus-os/nitro` makes Nitro's Swift and C++ core build on
  Linux: `Darwin` imports become platform conditionals, SimdUTF builds for
  Linux x86_64, and the flags that reach `unsafeFlags` become declarations
  SwiftPM accepts. `nitro-core` gains `@Nucleus`, taking `swift` or `c++`,
  and Nitrogen generates each spec's Nucleus interface: Swift protocols
  bridged as on Apple, compiled for macOS and Linux.
- **Layout FFI.** Generate and validate the layout adapter under native
  Phase 2. Keep provider pointers native. Test invalidation and runtime
  isolation before the renderer uses the interface.
- **Registries.** `HybridClassRegistry` stops being a static map filled at
  load time: generated registration returns its classes as a table, and
  installing Nitro takes the runtime's registry beside its dispatcher.
  `NitroModulesProxy` reads only that registry, so a runtime creates by name
  only the classes its host gave it, while an object passed in from
  elsewhere works there.
- **Runtime.** `JavaScriptRuntime` owns one Hermes runtime and its thread's
  event loop: tasks run in order, microtasks drain after each task, timers
  fire, and animation-frame callbacks run from NucleusUI's frame callbacks.
  It installs Nitro with the runtime's dispatcher and registry. The main
  runtime's loop is the main actor's.
- **Core specs.** `nitro-ui-core`'s timers, animation frames, logger,
  performance, platform, and URL specs gain `@Nucleus` implementations; URL
  uses NitroUI's shared C++ over Ada. `Platform.OS` reports `macos` or
  `linux`.

Gate: on macOS and Linux x86_64, Nitro's standalone TypeScript suite passes
in a `JavaScriptRuntime` against its C++ test objects and `@Nucleus` Swift
test objects; timers, microtasks, and animation frames run in the order the
HTML event loop specifies; a runtime whose registry omits a class fails to
look it up exactly as for an unregistered name, while an object of that class
explicitly approved for transfer works there. Reject a UI-owned instance
passed to a worker even if its creator retained the wrapper.

## Phase 3 — Render NitroUI views with NucleusUI

- **Fork.** NitroUI's renderer specs gain `@Nucleus`. Its bundler gains the
  `nucleus` platform, which libraries reach through the `nitro-ui` export
  condition as on iOS and Android. Its CLI gains the `nucleus` platform,
  which builds the application's `nucleus/` Swift package and launches it as
  `ios` drives Xcode.
- **Views.** `Application` and `WindowScene` map to the NucleusUI application
  and its scenes; `Window` and `ViewController` to a NucleusUI window and its
  root view; `View` and `ContainerView` to `View`; `Label` to NucleusUI's
  text; `ScrollView` and `ScrollViewContent` to `ScrollView`; `ListView` to
  `ListView` with its cell reuse; `ImageView`, `Image`, and `ImageLoader` to
  NucleusUI's image pipeline; `TextInput` to `TextField` and `TextView` over
  the host's text input; and `MaskedView`, `Screen`, `Appearance`, `Fonts`,
  and `Keyboard`, whose inset is zero for a hardware keyboard.
- **Layout.** Route child mutations through NucleusUI once. Adapt the
  host configuration to avoid repeating them through layout FFI. Test
  speculative creation, reordering, hide, detach and stale callbacks.
- **Windows.** Keep `registerApp` for ordinary scenes. Use disposable
  `renderRoot` registrations for native containers, including multiple
  roots on one runtime. Run native Phase 3 before accepting the renderer.

Gate: on macOS and Linux x86_64, NitroUI's renderer tests pass in a Nucleus
application through `nitro-ui-harness`, which the fork extends to the
`nucleus` platform; a counter, image, input, list, and text application mount,
update, and unmount; a
10,000-row list scrolls with bounded visible and prefetched cells; a text input
edits through an input method; a prop update reaches the first eligible scene revision after its
commit, with no partial frame.

## Phase 4 — Recognize gestures and animate views

- **Recognizers.** NitroUI's tap, pan, and long-press recognizers are
  NucleusUI gesture recognizers, resolved by NucleusUI's rules.
  `gestureRecognizerShouldBegin` runs synchronously when NucleusUI asks
  whether the recognizer may begin, and callbacks receive the recognizer and
  its view.
- **Desktop gestures.** The fork adds pinch, rotation, and hover recognizers
  and the simultaneous and require-to-fail relations to NitroUI's specs.
  Pinch and rotation take trackpad gestures or two touches, and a pan can
  take trackpad scrolling.
- **Animators.** `animate` and `animateSpring` open a NucleusUI animation
  transaction in which property changes animate, and `Animator` starts,
  pauses, and stops it. NucleusUI evaluates animations wherever it presents
  them, on the render executor under Phase 5 of the render concurrency plan.
  User and React callbacks stay on their UI owner. Deliver completion for
  the presented revision once, even if React replaces the view meanwhile.
- **Presentation relationships.** Bind the [native presentation graph](../../graphics/render-concurrency-and-presentation-pipeline-plan.md#phase-5--animate-and-scroll-on-the-render-executor)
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

Gate: on macOS and Linux x86_64, each recognizer recognizes its gesture from
a mouse, a trackpad, and touch; a `gestureRecognizerShouldBegin` that returns
false lets an enclosing scroll view take the drag; a single tap that requires
a double tap to fail waits for it; a spring animator settles a view's scale
and reports completion; stopping an animator leaves the view where it was.

## Phase 5 — Complete the desktop

Apply native Phase 4 to mixed interaction and virtualized collections.
Use optional capability contracts for hardware-dependent features.

- **Pointer.** The fork adds hover enter and leave, mouse buttons, scroll
  wheels and trackpad scrolling with their phases, and cursor shape to
  NitroUI's `View`.
- **Keys and focus.** The fork adds focusable views, tab order, focus and
  blur, and key down and up with the key, the physical code, and modifier
  flags. A view receives the keys the NucleusUI keymap does not bind, and
  focus follows NucleusUI's focus chain.
- **Commands and menus.** `@nucleus-os/menus` presents application menus and
  context menus through the commands of Phase 1 of the desktop foundations
  plan. An application menu item registers a command under a stable ID in
  the application's namespace, handled in JavaScript, so it appears in the
  palette and takes user bindings. A context menu presents command items and
  choice items, and resolves with the chosen choice's key.
- **Windows.** `@nucleus-os/window` opens, closes, zooms, and fullscreens
  windows through the desktop foundations window service, and each window an
  application opens is a scene its root callback fills.
- **Navigation.** `nitro-ui-navigation`'s stack, tab, and split navigators
  present through NucleusUI's tab and split views.
- **Platform services.** Appearance, clipboard, and opening URLs reach their
  NucleusUI services.
- **Accessibility.** The fork adds accessibility props (label, role, value,
  state, actions, and hidden) to the common view contract where semantics agree, and
  Nucleus projects them into the NucleusUI accessibility tree.

Gate: on macOS and Linux x86_64, a test application hovers, right-clicks for
a context menu whose choice resolves its promise, scrolls with a wheel and a
trackpad, moves focus with Tab and answers `KeyW` by its code on a French
layout, runs an application menu command from its key binding, opens a
second window and fullscreens it, navigates a stack and a tab navigator, and
exposes its views' labels and roles to the platform accessibility API.

## Phase 6 — Fetch and open WebSockets

`nitro-networking` runs on Nucleus unchanged in its JavaScript and its Swift:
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

## Phase 7 — Develop against the dev server

- **Dev server.** NitroUI's dev server serves `nucleus` builds, and Fast
  Refresh applies edits while keeping component state.
- **Development UI.** `nitro-ui-dev`'s specs gain `@Nucleus` implementations
  over NucleusUI: the developer menu, opened by a command with a default key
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

## Phase 8 — Run JavaScript off the main actor with Worklets

- **Host.** `nucleus-os/react-native-worklets` adds an installation entry
  that needs no TurboModule and replaces the three React Native headers its
  C++ core includes (`CallInvoker`, `JSBigString`, and
  `react_native_assert`) with interfaces the host implements. The Nucleus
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

Gate: on macOS and Linux x86_64, a worker runtime computes a result while the
main actor keeps presenting; a shareable hybrid object created in the main runtime is
captured by a worklet, called in a runtime driven by its creator's queue, and
its promise settles there; a `Sync` callback from that runtime returns its
value to native code synchronously; a callback whose runtime was destroyed
fails with an error, not a crash; `js-debug` stops at a breakpoint in a
worklet.

## Phase 9 — Compile release builds with Static Hermes

Complete the upstream upgrade rehearsal, including release FFI generation
and comparison against development behavior.

Release builds compile React, its reconciler, NitroUI's renderer, and the
NitroUI packages an application imports to C with `shermes`, as NitroUI's
`--static-framework-output` does, and the application target compiles that C.
The application's own code ships as Hermes bytecode with its source map, and
the build keeps its native symbols beside it.

Gate: on macOS and Linux x86_64, the release list application launches, its
time from launch to first frame is recorded in the render benchmarks beside
the bytecode-only build's, an exception thrown in release maps through the
source map to its TypeScript line, and the release binary contains no
inspector.

## Phase 10 — Retire React Native

Achieved with the frameworks cutover, before the NitroUI runtime landed:
`NucleusReactRuntime`, its C++ bridges, tests, benchmarks, and sanitizer
harness, the `react-native/` workspace and test apps, the React Native,
Hermes, folly, glog, fmt, double-conversion, and fast_float submodules, and
SwiftNIO, NIO-SSL, and AsyncHTTPClient, which only React Native used, left
the repository; Bun left hygiene and CI. The architecture documents and the
agent guide no longer describe React Native, and the superseded React Native
plans were deleted. The Android host's content becomes NitroUI content under
the [Android render stack plan](../../platforms/android/android-render-stack-plan.md). Hermes returns
as a Collider product under the [Hermes runtime plan](hermes-runtime-plan.md).
