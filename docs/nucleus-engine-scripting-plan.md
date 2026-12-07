# Nucleus engine scripting plan

Status: active. Phase 1 follows Phases 3 and 4 of the [Nitro plan](nitro-plan.md),
which builds the binding layer both runtimes use.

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
  executor, driven by the fixed tick and never by React. React Native UI runs in
  its own runtime on its own JavaScript thread. UI reads world state through
  subscriptions and changes it only by sending commands the world applies at the
  start of a tick.
- **Gameplay is deterministic.** The same gameplay bundle on the same inputs
  produces the same world on every supported architecture, so an authoritative
  server and a predicting client run the same code. Gameplay scripts read time
  and randomness only from the engine, use the engine's deterministic math
  instead of `Math`'s transcendental functions and `Math.random`, and keep
  their state in components rather than in closures, which also makes hot
  reload lossless.

Applications and React Native libraries extend the same layer through Phase 5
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

Gate: a recorded input stream run through a gameplay bundle replays to
identical per-tick world-state hashes on macOS arm64, Linux arm64, and Linux
x86_64; a system updating 100,000 entities' positions spends no more than one
copy in and one copy out per column, measured through Tracy; the lint
configuration rejects each forbidden API.

## Phase 2 — Reload gameplay without losing state

Gameplay bundles are built by the project tool from TypeScript. A reload
replaces the bundle between ticks: systems and TypeScript component schemas
re-register, components whose schema is unchanged keep their values, and a
changed schema migrates by field name, with new fields zeroed.

Gate: editing a system's update in a running world changes its behaviour on the
next tick with every entity's components intact, and a schema change migrates
fields by name.

## Phase 3 — Connect React Native UI to the world

A React Native application hosting a world reads it through `useWorldQuery`,
which subscribes to a query's values as of the last completed tick, and sends
commands through `useWorldCommands`. Subscriptions are updated once per tick
from the render-extraction snapshot, and UI never reads live columns. Engine
projects' native modules, Nitro specs declared for both contexts, are visible
to both runtimes.

Gate: a HUD bound to a component updates once per tick without blocking the
simulation, a command sent from UI applies at the start of the next tick, and
a project module is callable from both runtimes.
