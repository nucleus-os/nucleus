# NitroUI platform plan

Status: active. Phases 1 and 2 are next and follow no other plan. Phase 3
follows Phase 7 of the [macOS Metal app host plan](macos-metal-app-host-plan.md)
and Phase 2 of the [Linux application host plan](linux-app-host-plan.md),
which supply text input. Phase 4 follows Phase 2 of the
[NucleusUI desktop foundations plan](nucleus-ui-desktop-foundations-plan.md),
and Phase 5 follows its Phases 4 and 5. Phase 10 follows every other phase.

This plan supersedes the React Native platform: the
[React Native platform completion](react-native-platform-completion-plan.md),
[JavaScript thread](react-native-javascript-thread-plan.md),
[development mode](react-native-development-mode-plan.md), and
[networking](rn-networking-and-websocket-plan.md) plans, and the
[Nitro plan](nitro-plan.md). The [NitroUI SDK plan](nitro-ui-sdk-plan.md)
publishes what it builds.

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
- **One view tree, one layout.** A NitroUI view on Nucleus is a NucleusUI
  view. NucleusUI lays out with Lynx Starlight through NitroUI's layout
  provider contract, so a NitroUI subtree inside a window composed in Swift,
  and a Swift view inside a NitroUI tree, lay out in one solve, and an
  application's frames match the Starlight frames NitroUI computes on iOS
  and Android.
- **Nitro is the only binding layer.** Nucleus builds Nitro from
  `nucleus-os/nitro`, which adds the `@Nucleus` platform. Every interface
  JavaScript calls (Nucleus's modules, NitroUI's, an application's, a
  library's, and the engine's) is a Nitro spec with a `@Nucleus`
  implementation in Swift or C++, compiled for macOS and Linux. Each runtime
  has its own Nitro registry and dispatcher.
- **NitroUI's specs, Nucleus's implementations.** `nucleus-os/nitro-ui`
  forks NitroUI to add `@Nucleus` to its specs and the `nucleus` platform to
  its bundler and CLI; the rest of its JavaScript is upstream's. The Swift
  implementations of those specs live in this repository, in the `nitro-ui/`
  workspace beside NucleusUI, because they change with NucleusUI. What a
  desktop needs and NitroUI's specs lack, such as hover, mouse buttons,
  scroll wheels, keys and focus, accessibility, pinch, rotation, and
  gesture relations, the fork adds to NitroUI's specs for every platform,
  never as Nucleus-only props.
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
  (Phase 4 of the
  [render concurrency plan](render-concurrency-and-presentation-pipeline-plan.md))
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
  which React time-slices.
- **Bundling is NitroUI's.** NitroUI's Rolldown bundler, with the React
  Compiler and Fast Refresh, runs on Bun. Worklets' Babel plugin runs as a
  Rolldown plugin through NitroUI's bundler plugin list.

## Phase 1 — Lay out NucleusUI with Starlight

- **Build.** NitroUI's `nitro-ui-layout` and `nitro-ui-layout-starlight`
  packages, Lynx Starlight at NitroUI's pin, build from source for macOS and
  Linux, and Starlight reaches protected main as a prebuilt task, keyed and
  published like Skia's, under Phase 6 of the
  [Go Collider rebuild](collider-go-rebuild-plan.md).
- **Nodes.** Every NucleusUI `View` owns one Starlight node through the
  provider contract. Its layout style sets the node's: display, direction,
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

- **Hermes.** Hermes `static_h` at NitroUI's pin builds from NitroUI's
  `nitro-hermes` Swift package, which the fork extends to Linux, in two
  flavors: release, and development with the debugger. It reaches protected
  main as the `hermes` prebuilt with its two compilers, `hermesc` and
  `shermes`.
- **Nitro.** `nucleus-os/nitro` makes Nitro's Swift and C++ core build on
  Linux: `Darwin` imports become platform conditionals, SimdUTF builds for
  Linux x86_64, and the flags that reach `unsafeFlags` become declarations
  SwiftPM accepts. `nitro-core` gains `@Nucleus`, taking `swift` or `c++`,
  and Nitrogen generates each spec's Nucleus interface: Swift protocols
  bridged as on Apple, compiled for macOS and Linux.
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
created natively and handed to the runtime works there.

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
- **Layout.** Every view's layout node is its Phase 1 Starlight node, so a
  hybrid view from another package, such as an application's own or the
  engine's `EngineView`, measures and lays out in the same tree.
- **Windows.** `registerApp` opens a window for each scene, and an
  application that registers its own root builds its windows from
  `Application.registerRoot`.

Gate: on macOS and Linux x86_64, NitroUI's renderer tests pass in a Nucleus
application through `nitro-ui-harness`, which the fork extends to the
`nucleus` platform; the counter, image, input, list, and text applications of
`react-native/test-apps`, ported to NitroUI, mount, update, and unmount; a
10,000-row list scrolls with only its visible rows mounted; a text input
edits through an input method; a prop update reaches the screen in the frame
whose commit made it.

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
  them, on the render executor once Phase 4 of the render concurrency plan
  lands.

Gate: on macOS and Linux x86_64, each recognizer recognizes its gesture from
a mouse, a trackpad, and touch; a `gestureRecognizerShouldBegin` that returns
false lets an enclosing scroll view take the drag; a single tap that requires
a double tap to fail waits for it; a spring animator settles a view's scale
and reports completion; stopping an animator leaves the view where it was.

## Phase 5 — Complete the desktop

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
  state, actions, and hidden) to NitroUI's `View` for every platform, and
  Nucleus projects them into the NucleusUI accessibility tree.

Gate: on macOS and Linux x86_64, a test application hovers, right-clicks for
a context menu whose choice resolves its promise, scrolls with a wheel and a
trackpad, moves focus with Tab and answers `KeyW` by its code on a French
layout, runs an application menu command from its key binding, opens a
second window and fullscreens it, navigates a stack and a tab navigator, and
exposes its views' labels and roles to the platform accessibility API.

## Phase 6 — Fetch and open WebSockets

`nitro-networking`'s specs gain `@Nucleus` implementations over the
AsyncHTTPClient and NIOWebSocket transports the networking plan built, moved
unchanged in behavior: TLS verification, bounded redirects that drop
caller-supplied `Authorization` and `Cookie` headers across origins, one
cookie jar for the application, streamed bodies with back pressure, text,
binary, URL-encoded, multipart, and Blob bodies, cancellation through
`AbortSignal`, and WebSocket text, binary, ping, and close frames. Callbacks
reach JavaScript only through the runtime's dispatcher.

Gate: the networking plan's local HTTP, HTTPS, and WebSocket fixtures pass
through `fetch` and `WebSocket` on macOS and Linux x86_64, including
redirects, cookies, cancellation mid-body, back pressure, malformed peers,
and teardown with requests and sockets in flight.

## Phase 7 — Develop against the dev server

- **Dev server.** NitroUI's dev server serves `nucleus` builds, and Fast
  Refresh applies edits while keeping component state.
- **Development UI.** `nitro-ui-dev`'s specs gain `@Nucleus` implementations
  over NucleusUI: the developer menu, opened by a command with a default key
  binding; the error sheet with symbolicated stacks and source excerpts;
  toasts; reload; and the launcher that picks a dev server.
- **Inspector.** Every runtime registers as a Chrome DevTools Protocol target
  through Hermes's CDP agent. The targets are listed through the DevTools
  discovery endpoints (`/json/list` and `/json/version`) and served over
  WebSocket on a loopback port, several sessions to a target at once, so
  Chrome DevTools, the [code editor](nucleus-code-editor-plan.md)'s
  `js-debug`, and the [engine developer tools](nucleus-engine-devtools-plan.md)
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
  a Rolldown plugin.
- **Runtimes.** Applications create worker runtimes, each on a thread of its
  own, and runtimes bound to a queue their creator drains, as an engine's
  render thread does. Each is a `JavaScriptRuntime` with NitroUI's globals
  and is an inspector target.
- **Nitro.** Nitro installs into every Worklets runtime with that runtime's
  dispatcher and the registry of the runtime that created it, or a subset its
  creator chooses, so promises and callbacks settle on the runtime that made
  the call. Nitro registers a serializer for hybrid objects with Worklets'
  custom serializables, so a hybrid object a worklet captures arrives as the
  same native object. A `Sync` callback created in a Worklets runtime runs
  synchronously when native code calls it on that runtime's thread.
  Destroying a runtime releases the references native code holds into it,
  and a later call to one of its callbacks fails with an error naming it.

Gate: on macOS and Linux x86_64, a worker runtime computes a result while the
main actor keeps presenting; a hybrid object created in the main runtime is
captured by a worklet, called in a runtime driven by its creator's queue, and
its promise settles there; a `Sync` callback from that runtime returns its
value to native code synchronously; a callback whose runtime was destroyed
fails with an error, not a crash; `js-debug` stops at a breakpoint in a
worklet.

## Phase 9 — Compile release builds with Static Hermes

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

React Native leaves the repository in one change:

- `NucleusReactRuntime`, its C++ bridge, the Fabric component views, the mount
  consumer, the React Native runtime host and JavaScript thread, and the
  Reanimated integration are deleted, with their tests and
  `react-native/test-apps`.
- The React Native, folly, glog, fmt, double-conversion, and fast_float
  submodules, the Reanimated and Worklets Bun patches, `@nucleus-os/app`'s
  Metro configuration and `nucleus-react`, and `@nucleus-os/metro-resolver`
  are deleted.
- Collider's React Native recipes and the `react-native` prebuilt are deleted;
  the `hermes` and Starlight prebuilts and the `nitro-ui/` workspace's
  recipes stand alone.
- The Android host's React Native content becomes NitroUI content under the
  [Android render stack plan](android-render-stack-plan.md).
- Every document that describes React Native's code describes the NitroUI
  platform instead: `CLAUDE.md`'s repository map and supported products; the
  [runtime](nucleus-runtime-architecture.md),
  [single-root SwiftPM](single-root-swiftpm-architecture.md),
  [accessibility](accessibility-architecture.md), CI, and Collider
  architectures; the [UI authoring model](ui-authoring-model.md); and the
  prebuilt native dependencies, hosted CI, contributor CI, and sanitizer
  lanes plans. The superseded React Native plans are deleted.

Gate: protected main's full graph passes with no React Native source, recipe,
or prebuilt; the render benchmarks record the NitroUI host's update-to-screen
latency and its main-actor time for updating 1,000 list rows on macOS and
Linux x86_64.
