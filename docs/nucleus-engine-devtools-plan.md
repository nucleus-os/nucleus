# Nucleus engine developer tools plan

Status: active. Phase 1 lands with Phase 4 of the
[engine projects and editor plan](nucleus-engine-projects-and-editor-plan.md),
whose hierarchy and inspector read the React tree through it. Phases 2
through 4 follow that phase, and Phase 3 also follows Phase 3 of the
[engine scripting plan](nucleus-engine-scripting-plan.md), whose render-thread
runtime it traces. Every phase follows Phase 4 of the
[React Native development mode plan](react-native-development-mode-plan.md),
which implements the inspector targets this plan attaches to.

## Invariant

The engine's developer tools are native NucleusUI panels that speak the
protocols React Native DevTools speaks: the Chrome DevTools Protocol (CDP) to
the inspector targets of React Native's `jsinspector-modern`, and React
DevTools' bridge protocol carried over it. No browser, web frontend, or
second instrumentation layer exists beside them.

- **One set of panels, two hosts.** The panels are NucleusUI views over a CDP
  session. The editor shows them as pane items beside the viewport, and a
  development build of the game shows them as an overlay over its own window.
  Both are Swift, not React Native, so they keep working while JavaScript is
  paused at a breakpoint or blocked in a long loop.
- **Sessions are in-process.** The runtime opens each session through
  `HostTarget::connect`, which takes a connection object and needs no
  WebSocket. The overlay uses its session directly, and the editor's panels
  relay theirs over the editor channel of the projects and editor plan.
  `HostTarget` serves several sessions at once, so the panels attach
  alongside the code editor's `js-debug` and React Native DevTools, which
  reach the same targets through Metro's inspector proxy.
- **One timeline.** While a trace records, the engine's `Profile` zones, GPU
  zones, frame marks, frame-listener runs, and garbage collections join React
  Native's own trace events (JavaScript sampling, event-loop tasks, frame
  timings, React's performance tracks, and `console.timeStamp` tracks) in one
  Chrome trace on one clock. The timeline panel, React Native DevTools'
  Performance panel, and Perfetto all read that trace. Tracy stays the
  profiler for native-only sessions, fed by the same `Profile` calls.
- **The scope is what engine developers need:** the React tree and props, a
  timeline, a console, and memory and frame counters. Breakpoints and
  stepping stay in the [code editor](nucleus-code-editor-plan.md)'s
  `js-debug` integration, and everything else, such as network inspection and
  heap snapshots, stays in React Native DevTools, which works unchanged
  because the targets speak standard CDP.
- **Development builds only.** Release builds link React Native's release
  flavor, which carries no inspector, and leave the panels and the overlay
  out. Frame counters are engine data, not CDP, so a release build reads them
  too.

The panels, the CDP client, and the React DevTools client are targets of the
engine repository in the source-available tier of the
[engine product boundary plan](nucleus-engine-product-boundary-plan.md),
because development builds of the runtime carry them, and the editor uses the
same targets.

## Phase 1 — Attach to the runtime and read the React tree

`DevToolsSession` is a CDP client in Swift: typed commands and events for the
domains the panels use, over a connection the runtime opens with
`HostTarget::connect`, either in-process or relayed over the editor channel.
Each engine's render-thread runtime registers with the host's inspector
target as a runtime target of its own, so the panels, `js-debug`, and React
Native DevTools see it beside the React Native runtime.

The React DevTools client implements the frontend side of React DevTools'
bridge, reached through React Native's Fusebox dispatcher over the
`Runtime.addBinding` binding. It applies the backend's operation messages,
which encode the tree as it mounts, updates, and unmounts, into a component
tree, and inspects an element for its props, hooks, owners, and the source
annotation of Phase 3 of the projects and editor plan. It speaks the bridge
protocol of the `react-devtools-core` the SDK pins, 6.1.5, asks the backend
for its protocol version when it connects, and fails with an error naming
both versions on a mismatch, so upgrading React DevTools re-runs this phase's
gate.

Gate: the editor's hierarchy shows the template project's React tree and
follows its commits; inspecting an element shows its props and source
location; the editor's session, `js-debug`, and React Native DevTools attach
to the same runtime at once and each receives the same `Debugger.paused`
event; the render-thread runtime appears as a target; a backend reporting
another bridge protocol version is refused with both versions named.

## Phase 2 — Show the console and the counters

The console panel lists each runtime's console calls, exceptions, and log
entries, with object previews expanded on demand through
`Runtime.getProperties`, source locations mapped through the bundle's source
maps, and an evaluation field bound to a chosen runtime: the React Native
runtime or an engine's render-thread runtime.

Each engine publishes `FrameStats` for its last frame in every build: frame
time, each frame-loop stage's time, GPU time, draw and triangle counts, the
time frame listeners spent, and its GPU and native memory from the resource
graph. `FrameStats` is immutable and readable from any runtime, so a game can
show its own. The counters panel plots them with each runtime's Hermes heap
size and the garbage collections of Phase 3 of the scripting plan.

Gate: a console message and an uncaught exception from the template project
appear at their TypeScript source lines; an object logged from a frame
listener expands in the panel; an expression evaluates in the render-thread
runtime; `FrameStats` read from TypeScript in a release build matches the
counters panel's values in a development build of the same scene.

## Phase 3 — Record one timeline

Recording starts React Native's tracing through CDP's `Tracing` domain.
While it records, `Profile` reports each zone to React Native's
`PerformanceTracer` through `reportTimeStamp`, the path `console.timeStamp`
uses, on a track named for its thread, timed on the tracer's clock; in
development builds this happens whether or not the build carries Tracy, and
release builds compile both out. GPU zones convert to the tracer's clock with
the calibration `GPUProfiler` already applies for Tracy. Frame marks, each
frame listener's run, and each garbage collection in a render-thread runtime
join the trace the same way.

The timeline panel shows a frame strip against the frame budget, one track
per thread (the main thread, the React Native JavaScript thread, each
engine's render thread, and each GPU queue), JavaScript samples as a flame
chart, React's tracks, and games' own `console.timeStamp` tracks, with zoom,
pan, and a summary of a selected range. A recording exports as a Chrome trace
file.

Gate: one recording of the template project shows, aligned on one timeline,
a frame's engine render zones, its GPU zones, a frame listener's run with its
JavaScript samples, a React commit, and a garbage collection; the exported
file opens in Perfetto and in React Native DevTools with the same events; the
panel pans and zooms a one-minute recording at 120 frames per second within
the editor's frame budget.

## Phase 4 — Overlay the tools on the game

Development builds of the runtime draw the panels as a NucleusUI overlay on
the game's window, opened and closed by a command with a default key binding
under the [NucleusUI desktop foundations](nucleus-ui-desktop-foundations-plan.md)
keymap. Its compact form is a heads-up display of the `FrameStats` counters
and the last seconds of the frame strip; its full form shows every panel.
Input over the overlay goes to the overlay and never reaches the game.

Gate: the overlay opens and closes on its binding; while the React Native
runtime is paused at a breakpoint, the heads-up display keeps updating and the
console shows the pause; the heads-up display adds no work to any render
thread and less than half a millisecond to the main thread per frame; a
release build contains neither the overlay nor the inspector.
