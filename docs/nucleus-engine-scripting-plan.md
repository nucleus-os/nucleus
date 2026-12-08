# Nucleus engine scripting plan

Status: active. Phase 1 follows Phases 3 and 4 of the [Nitro plan](nitro-plan.md),
which builds the binding layer both runtimes use. Phase 5 also follows Phase 9 of the
[React Native SDK plan](react-native-sdk-plan.md) and the renderer of the
[engine core plan](nucleus-engine-core-plan.md).

## Invariant

Engine projects write most gameplay logic and environment behaviour in
TypeScript and the parts that need native speed or platform access in Swift or
C++. One binding layer connects them, and it is the only way
first-party native code becomes callable from JavaScript, for gameplay scripts
and for React Native UI alike.

- **Nitro is the binding layer.** A native interface is a Nitro spec with a
  `@Nucleus` implementation in Swift or C++, built from the fork the
  [Nitro plan](nitro-plan.md) owns. Nitrogen generates the JSI glue and the
  TypeScript declarations from the spec, so the two cannot disagree.
- **Calls are synchronous JSI calls** with no bridge and no serialization.
  Native objects pass to JavaScript as objects with methods, not only as
  singleton modules, and are released when the JavaScript object is collected.
- **C++ binds directly.** A C++ library is implemented against the C++
  interface Nitrogen generates for its spec, without a Swift wrapper.
- **Gameplay runs in its own Hermes runtime** on the world's simulation
  executor, driven by the fixed tick. React Native UI runs in its own runtime on
  its own JavaScript thread, as the
  [runtime architecture](nucleus-runtime-architecture.md) describes. UI reads
  world state through subscriptions delivered on its JavaScript thread and
  changes it only by sending commands the world applies at the start of a tick.
  Both runtimes are built from the same pieces: a runtime owned by one thread,
  calls from Swift queued to that thread in order, and work for the main actor
  posted to its queue.
- **Gameplay is written as plain TypeScript systems or as React components.**
  Systems are the foundation: a query and an update over typed-array columns.
  React is an optional authoring layer over the same world, rendered by the
  engine's own reconciler inside the gameplay runtime. Its components declare
  entities and their components, a commit becomes world commands applied
  between systems, and hooks register ordinary systems. A project uses either
  or both in one bundle. React decides what exists and how it is wired;
  per-entity, per-tick work stays in systems. The UI and the game remain two
  React trees in two runtimes that share hooks and command types.
- **Gameplay is deterministic.** The same gameplay bundle on the same inputs
  produces the same world on every supported architecture, so an authoritative
  server and a predicting client run the same code. Gameplay scripts read time
  and randomness only from the engine, use the engine's deterministic math
  instead of `Math`'s transcendental functions and `Math.random`, and keep
  their state in components rather than in closures, which also makes hot
  reload lossless. React gameplay follows the same rule: it renders and commits
  synchronously at a fixed point in the tick with no scheduler and no
  time-slicing, its effects run inside that commit, and it keeps no gameplay
  state in `useState` or refs, so its tree is a function of world state and
  props that rollback and prediction re-derive.

Applications and React Native libraries extend the same layer through Phase 7
of the [React Native SDK plan](react-native-sdk-plan.md).

## Phase 1 — Build the gameplay runtime

`EngineScript` owns one Hermes runtime per world, created and called only on
the world's simulation executor. A gameplay bundle registers systems with a
query and an update function, and components declared in TypeScript with a
schema of fixed-size numeric fields, which `EngineWorld` registers like Swift
components. Before a system's update, the runtime copies the queried component
columns into staging `ArrayBuffer`s it reuses across ticks and passes them as
typed-array views; after the update it copies the writable columns back. A
script that keeps a view sees stale values, never freed memory. Systems run in
a declared order inside the tick, and world commands, spawning, and despawning
apply between systems.

The engine supplies a deterministic math library implemented in JavaScript
over IEEE double arithmetic, a seeded random generator per world, and the
tick's fixed time. An ESLint configuration shipped with the engine rejects
`Math.random`, `Date`, and `Math`'s transcendental functions in gameplay
sources.

Gate: a recorded input stream run through a gameplay bundle replays to identical
per-tick world-state hashes on macOS arm64 and Linux x86_64; a system updating
100,000 entities' positions spends no more than one copy in and one copy out per
column, measured through Tracy; the lint configuration rejects each forbidden
API.

## Phase 2 — Reload gameplay without losing state

Gameplay bundles are built by the project tool from TypeScript. A reload
replaces the bundle between ticks: systems and TypeScript component schemas
re-register, components whose schema is unchanged keep their values, and a
changed schema migrates by field name, with new fields zeroed.

Gate: editing a system's update in a running world changes its behaviour on the
next tick with every entity's components intact, and a schema change migrates
fields by name.

## Phase 3 — Author gameplay with React

`@nucleus-os/engine-react` is a React reconciler driven by the gameplay
runtime's tick. Rendering and committing are synchronous: a state change
schedules nothing, and the reconciler renders at one point in the tick, after
input and before the first system. A host component per entity and per
TypeScript component turns creation, update, and removal into spawn, write, and
despawn commands applied before systems run; `useSystem` registers a system
with a query and an update, `useQuery` reads values as of the last committed
tick for rendering decisions, and `useTick` runs once per tick inside the
commit. Effects run inside the commit. The engine's ESLint configuration
rejects `useState`, `useReducer`, and `useRef` holding gameplay values,
`setTimeout`, and `requestAnimationFrame` in gameplay sources; React state for
editor-only tools stays outside gameplay bundles. Reload replaces the bundle as
in Phase 2 and re-renders the tree from world state.

Gate: a scene authored in React replays a recorded input stream to identical
per-tick world-state hashes on macOS arm64 and Linux x86_64, and to the same
hashes as the equivalent plain-system scene; reloading an edited component
keeps every entity's components; 10,000 entities declared through React add no
reconciler work on ticks where their declaring props are unchanged, measured
through Tracy; the lint configuration rejects each forbidden API.

## Phase 4 — Connect React Native UI to the world

A React Native application hosting a world reads it through `useWorldQuery`,
which subscribes to a query's values as of the last completed tick, and sends
commands through `useWorldCommands`. Updates arrive on the UI runtime's
JavaScript thread; the simulation executor never waits for it. These hooks and
command types are the ones game React uses. Subscriptions are updated once per tick
from the render-extraction snapshot, and UI never reads live columns. Engine
projects' native modules, Nitro specs declared for both contexts, are visible
to both runtimes.

Gate: a HUD bound to a component updates once per tick without blocking the
simulation, a command sent from UI applies at the start of the next tick, and
a project module is callable from both runtimes.

## Phase 5 — Embed application surfaces in the world

A React Native runtime renders into the world as a surface: a three.js or React
Three Fiber minigame on an in-world computer screen, a React Native panel on a
terminal or tablet, and later a CEF page. The surface's runtime is a
presentation runtime like the UI's, separate from the gameplay runtime, and
changes the world only through the commands of Phase 4.

- **Shared textures, never waited on.** The surface renders offscreen on its
  own GPU device -- the Dawn device of Phase 8 of the
  [React Native SDK plan](react-native-sdk-plan.md) for WebGPU content -- into
  a small ring of textures whose memory the engine shares: IOSurface on macOS,
  DMA-BUF or Vulkan external memory on Linux. GPU fences, shared events on
  Metal and semaphores on Vulkan, order each texture's writes before the
  engine's reads. Each engine frame samples the newest finished texture and
  never waits for one, so a slow or failing surface cannot stall or corrupt the
  world's frame.
- **Materials sample external textures.** The renderer imports a shared texture
  as a material input, so a surface is lit, reflected, tone-mapped, and
  post-processed like any other material in the world. This is the renderer's
  inbound counterpart of the external-image path engine frames leave through.
- **Input reaches the surface through the world.** A ray from the player's
  crosshair, cursor, or hand that hits a surface's mesh becomes a UV coordinate
  and then a pointer event in the surface's coordinates, so React Three Fiber's
  raycasting and `onClick` work unchanged. A surface the player is using takes
  keyboard and controller focus until released.
- **Lifecycle follows visibility.** A surface starts when it may be seen,
  lowers its rate and resolution with distance, suspends when unseen, and is
  torn down when unloaded.
- **Outcomes are commands.** A surface reports a result -- a score, a puzzle
  solved -- through `useWorldCommands`; an authoritative server treats such
  commands as untrusted input and validates them.

Spatial audio from a surface waits for a Web Audio plan.

Gate: on macOS and Linux x86_64, a React Three Fiber minigame on an in-world
computer screen is playable from the world with the crosshair and from the
keyboard, renders lit and post-processed with the world, keeps the world at its
full frame rate while the minigame renders at its own, suspends when the screen
is unseen, and sends its score to the world as a command applied on the next
tick.

