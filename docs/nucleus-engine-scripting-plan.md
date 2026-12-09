# Nucleus engine scripting plan

Status: active. Phase 1 follows Phase 5 of the
[engine core plan](nucleus-engine-core-plan.md) and Phases 3 and 4 of the
[Nitro plan](nitro-plan.md), which build the binding layer and its Worklets
support. Phase 4 also follows Phase 7 of the
[React Native platform completion plan](react-native-platform-completion-plan.md),
which brings React Native Gesture Handler. Phase 5 follows Phase 7 of the
engine core plan, and Phase 8 also follows Phase 10 of the
[React Native SDK plan](react-native-sdk-plan.md).

## Invariant

A game made with `NucleusEngine` is a React Native application. The engine is
a set of Nitro hybrid objects and one hybrid view, which the application
creates, holds, and disposes like any other native module. The engine adds no
gameplay runtime or framework and exposes no world model: game logic is React,
plain TypeScript, Swift, or C++, built from what React Native, Nitro,
Worklets, and Reanimated already provide, and the game decides where its
state lives.

- **Nitro is the only binding layer.** Every engine interface, and every
  interface a project's or an addon's native code exposes, is a Nitro spec
  with a `@Nucleus` implementation in Swift or C++. The engine uses Nitro's
  own hybrid objects, hybrid views, callbacks, promises, `ArrayBuffer`s, and
  structures, and adds no binding mechanism beside them.
- **The engine is objects.** `Engine` is a hybrid object an application
  creates, and an application may create several. Loading a model or creating
  a camera, a light, or a physics world returns an object.
  Entities are numbers, vectors and quaternions are tuples, a matrix is a
  16-element tuple, and bulk data such as vertices and instance transforms is
  an `ArrayBuffer`. Hot paths have bulk forms over `ArrayBuffer`s: setting or
  reading the transforms of many entities, or reading many bodies' positions
  and velocities, is one call, so code that touches thousands of entities a
  frame allocates nothing per entity. `EngineView` is a hybrid view, a
  NucleusUI view, that presents one camera of one engine; several views can
  present one engine.
- **Objects take no paths or URLs.** No engine object takes a file path, a
  URL, or a process-wide name. Assets resolve through the asset source a
  runtime was given: for a React Native application, the asset references
  `require` produces, and for a game that downloads content, an asset source
  over the downloaded packs. What a runtime can reach is decided by the
  objects it holds and by its Nitro registry.
- **Each engine owns a render thread.** Every scene mutation, GPU submission,
  and per-frame callback of an engine happens on its render thread. Each
  method's spec states its thread class:
  - *render-thread* methods run synchronously and throw when called on any
    other thread;
  - *asynchronous* methods, such as loading, are callable from any runtime and
    return a promise that settles on the caller's runtime;
  - *controllers* are thread-safe: their setters write a slot or enqueue into
    a bounded queue, which the render thread drains at the start of a frame;
  - *immutable* objects are readable from any thread.

  No write is buffered implicitly, and no lock guards the engine.
- **JavaScript reaches the render thread through Worklets.** On first use the
  engine creates a Worklets runtime on its render thread, through Worklets'
  `createWorkletRuntime` with a queue the render thread drains.
  `runOnRenderThread(engine, worklet)` runs a worklet there and resolves with
  its result. A hybrid object a worklet captures arrives as the same native
  object, through Phase 4 of the Nitro plan.
- **The frame loop is native.** Each frame runs the stages of engine core
  Phase 5 in order on the render thread: queued jobs, controller and binding
  drains, uploads, frame listeners, native systems such as animation and
  physics, then every view. An engine renders continuously or on demand, and
  on demand it renders only when something requests a frame. A scene that
  nothing changes runs no JavaScript and renders no frames.
- **Frame listeners are the only per-frame JavaScript.**
  `engine.addOnFrameListener(listener)` takes a worklet that receives
  `FrameInfo` (timestamp, delta, elapsed time, and frame index) and returns
  whether it needs another frame. It runs on the render thread with
  render-thread methods available, and the subscription it returns can be
  removed from any runtime. Native code adds frame listeners through the
  engine's Swift API, so a hot loop moves into Swift or C++ without changing
  anything around it.
- **Reanimated drives engine values.** A binding object takes a Reanimated
  shared value for a transform or a numeric value. A listener on Reanimated's
  UI runtime writes each new value into the binding's slot, which the render
  thread drains at the start of its next frame; the render thread never reads
  a shared value synchronously. Gesture handlers on the UI runtime write to
  bindings and controllers the same way.
- **React is plain React.** `@nucleus-engine/react` is components and hooks
  written only against the public objects, with no custom reconciler. Props
  are absolute: a transform prop is the transform, never a delta. A component
  creates its objects in effects and disposes them in their cleanup, so
  StrictMode's double mount and Fast Refresh are safe, and each React commit's
  render-thread work runs as one job. Everything a component does, a game can
  do with the objects directly.
- **Audio is the application's.** The engine has no mixer: a game plays,
  spatializes, and records sound through `react-native-audio-api`'s Web Audio
  graph, Phase 9 of the [React Native SDK plan](react-native-sdk-plan.md),
  and places its panners and listener from engine state.
- **Ownership is explicit.** Every object that holds native resources has
  `dispose()`. An engine keeps its objects in a resource graph, so disposing
  an object disposes what depends on it. An object's state (live, disposing,
  or destroyed) is shared by its wrappers in every runtime, so a call on a
  disposed object throws instead of crashing. Destruction runs as a
  render-thread job. Garbage collection is only the fallback, and each object
  reports its native size through Nitro's external memory size.
  `engine.shutdown()` resolves once the render thread has released
  everything, and a JavaScript reload shuts every engine down.

React Native UI is the same application's React tree, so a heads-up display
reads game state from wherever the game keeps it. Plain TypeScript that should
stay off the JavaScript thread runs in a Worklets worker runtime. Applications
and React Native libraries extend the same layer through Phase 7 of the
React Native SDK plan.

The design follows the Nitro-based second version of react-native-filament
([margelo/react-native-filament#357](https://github.com/margelo/react-native-filament/pull/357)),
proven on React Native 0.83, Nitro 0.37, Worklets 0.7, and Reanimated 4.2.
Nucleus pins React Native 0.89, Worklets 0.14, Reanimated 4.8, and its own
Nitro fork, so each gate re-proves its part on those versions, including the
failures that work met: a Worklets runtime recreated at a destroyed runtime's
address, promises in a render-thread runtime that never settle, a callback
returning `void` that Nitro runs asynchronously, and a worklet's cleanup
function moved to a runtime that cannot unpack it.

## Phase 1 — Expose the engine as Nitro objects

`@nucleus-engine/core` publishes the engine's specs, and `NucleusEngine`
implements them in Swift over the scene and frame loop of engine core Phase 5.
`Engine` starts the render thread and owns everything made from it: models
loaded asynchronously from the runtime's asset source, entities and their
transforms with the bulk transform calls, model instances, cameras, and lights,
each method in its thread class. The resource graph, the shared object state,
render-thread destruction, external memory sizes, and `shutdown()` land with
them, and the React Native host shuts every engine down before a reload.

Gate: on macOS and Linux x86_64, a test application loads a model, places
instances of it, and disposes them; a render-thread method called from the
JavaScript thread throws an error naming its thread class; a call on a
disposed object throws; disposing a model disposes its instances; setting the
transforms of 10,000 entities through one bulk call allocates no JavaScript
object per entity; a thousand engines created and shut down in sequence, and a
hundred reloads with engines live, leave the process's GPU and native memory
where they started.

## Phase 2 — Present engines in views

`EngineView` is a Nitro hybrid view whose NucleusUI implementation shows one
camera of one engine through `ExternalImageView`. Several views present one
engine, each at its own size and scale. An engine renders continuously, paced
by its views' displays, or on demand, when a job, a controller, a binding, or
`requestFrame()` asks for a frame.

Gate: two views present one engine from two cameras; an on-demand engine with
an unchanging scene renders no frames and runs no JavaScript while idle; a
continuously rendering static scene runs no JavaScript per frame and allocates
nothing on the render thread in steady state, measured through Tracy.

## Phase 3 — Run JavaScript on the render thread

The engine binds a Worklets runtime to its render thread on first use. It
drains the runtime's promise microtasks after each job and after each frame's
listeners, so `await` in a render-thread worklet progresses. At shutdown it
returns the runtime to a pool instead of destroying it, because Worklets
caches values by runtime address. `runOnRenderThread` and frame listeners land
with it. A frame listener is a Nitro `Sync` callback returning a boolean,
because Nitro runs a callback returning `void` asynchronously. Removing a
subscription never moves the worklet's cleanup to another runtime. Hermes
reports each garbage collection in the render-thread runtime through its GC
event callback, and the engine records it in Tracy beside the frame it
delayed.

Gate: a frame listener moves 10,000 instances every frame through the bulk
transform call within the frame budget and allocates nothing on its runtime's
heap in steady state; over a ten-minute run, a listener that allocates a tuple
per entity for 10,000 entities a frame never misses a 60 fps frame deadline
because of a collection; a render-thread worklet that awaits an engine promise
resumes before the next frame; a listener that returns false lets an on-demand
engine go idle; a thousand engines created and shut down in sequence, each with
a listener, run without a crash; a hybrid object created on the JavaScript
thread is called from a frame listener.

## Phase 4 — Drive engines from Reanimated and gestures

Transform bindings and value bindings take Reanimated shared values or values
set from any runtime. Controllers (a camera's target, an animation parameter,
a body's velocity) take setters from any runtime through bounded queues. A
gesture handler on Reanimated's UI runtime drives both without involving the
JavaScript thread, and a frame listener drives them from controllers and the
locked pointer, which the [game input plan](nucleus-game-input-plan.md)'s
objects let it poll on the render thread.

Gate: a transform driven by a Reanimated spring reaches the screen within one
vsync of the shared value's update at the 95th percentile; a pan gesture turns
the camera while the JavaScript thread is blocked; a controller whose queue is
full rejects the setter with an error instead of blocking its caller.

## Phase 5 — Expose physics

`PhysicsWorld` wraps a Jolt world of engine core Phase 7. Bodies bind to
entities and move them natively. A world steps itself each frame unless it is
created with automatic stepping off; then it steps only when the game calls
`step(dt)`, from a frame listener or from native code. Bodies' positions,
rotations, and velocities read into an `ArrayBuffer` in one call. Ray, shape,
and sweep queries are render-thread methods, and contacts reach contact
listeners on the render thread.

Gate: 1,000 bodies falling onto a mesh move their entities with no JavaScript
per frame; reading 1,000 bodies' positions in one call allocates no JavaScript
object per body; a world stepped from a frame listener by fixed deltas replays
identically within one build and architecture.

## Phase 6 — Compose scenes with React

`@nucleus-engine/react` provides components for engines, views, models,
cameras, lights, and physics bodies, and hooks that return a
component's objects so game code can use them directly. Props take values,
shared values, or bindings. Each React commit collects its render-thread work
into one job.

Gate: a scene composed in React renders the same frame as the same scene built
from the objects directly; mounted under StrictMode, it ends with each object
created once and none leaked; changing one prop on 1,000 instances in one
commit runs one render-thread job; a Fast Refresh edit to one component keeps
its state and leaves the scene's other objects untouched.

## Phase 7 — Extend engines from project native code

A project's `native/` package declares Nitro specs implemented in Swift or C++
that take `Engine` and its objects as arguments and use the engine's Swift API
on the render thread: native frame listeners, systems in the native-systems
stage, and render passes. A C++ implementation implements its spec's
generated C++ interface without a Swift wrapper.

Gate: a project module's Swift frame listener updates 100,000 instances within
the frame budget; a C++ module's object is called from the JavaScript thread
and from a frame listener; a project render pass draws in a view; a Worklets
worker runtime runs a TypeScript computation and hands its result to a frame
listener without blocking the JavaScript thread; one flocking workload over
10,000 entities runs as a TypeScript frame listener using the bulk calls and
as a Swift frame listener, both are timed through Tracy on macOS and Linux
x86_64, and the engine's TypeScript documentation publishes both timings so
developers can see when to move a loop into native code.

## Phase 8 — Embed application surfaces in the world

A React Native root of the application renders into the world as a surface: a
three.js or React Three Fiber minigame on an in-world computer screen, a
React Native panel on a terminal or tablet, and later a CEF page.

- **Shared textures, never waited on.** The surface renders offscreen on its
  own GPU device (the Dawn device of Phase 8 of the React Native SDK plan for
  WebGPU content) into a small ring of textures whose memory the engine
  shares: IOSurface on macOS, DMA-BUF or Vulkan external memory on Linux. GPU
  fences, shared events on Metal and semaphores on Vulkan, order each
  texture's writes before the engine's reads. Each engine frame samples the
  newest finished texture and never waits for one, so a slow or failing
  surface cannot stall or corrupt the engine's frame.
- **Materials sample external textures.** The renderer imports a shared
  texture as a material input, so a surface is lit, reflected, tone-mapped,
  and post-processed like any other material. This is the renderer's inbound
  counterpart of the external-image path engine frames leave through.
- **Input reaches the surface through the scene.** A ray from the player's
  crosshair, cursor, or hand that hits a surface's mesh becomes a UV
  coordinate and then a pointer event in the surface's coordinates, so React
  Three Fiber's raycasting and `onClick` work unchanged. A surface the player
  is using takes keyboard and controller focus until released.
- **Lifecycle follows visibility.** A surface starts when it may be seen,
  lowers its rate and resolution with distance, suspends when unseen, and is
  torn down when unloaded.
- **Outcomes are ordinary JavaScript.** The surface is a root of the same
  application, so it reports a result, such as a score or a solved puzzle, to
  the game's state directly.

A surface's sound plays through `react-native-audio-api` like the rest of the
game's, through a panner the game places at the surface.

Gate: on macOS and Linux x86_64, a React Three Fiber minigame on an in-world
computer screen is playable with the crosshair and from the keyboard, renders
lit and post-processed with the scene, keeps the engine at its full frame rate
while the minigame renders at its own, suspends when the screen is unseen, and
reports its score to the game's state.
