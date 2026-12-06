# Nucleus engine scripting plan

Status: active.

## Invariant

Engine projects write most gameplay logic and environment behaviour in
TypeScript and the parts that need native speed or platform access in Swift, or
in C++ behind Swift. One binding layer connects them, and it is the only way
first-party native code becomes callable from JavaScript, for gameplay scripts
and for React Native UI alike.

- **Swift is the source of truth.** A native interface is declared once, in
  Swift, with the binding macros. The macros generate the JSI glue at compile
  time, and a declaration generator emits the TypeScript declarations from the
  same source. Both share one syntax library, so the generated glue and the
  generated types cannot disagree. No handwritten TypeScript spec and no
  separate codegen step exist for first-party modules.
- **Calls are synchronous JSI calls** with no bridge and no serialization.
  Native objects pass to JavaScript as objects with methods, not only as
  singleton modules, and are released when the JavaScript object is collected.
- **C++ reaches JavaScript through Swift.** A C++ library is wrapped in Swift
  through the root package's C++ interoperability and bound like any Swift
  code, so there is one binding path.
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

Third-party React Native libraries keep the public TurboModule and Fabric
codegen path; the binding layer replaces only first-party modules.

## Phase 1 — Build the binding macros

`NucleusScript` provides the attached macros `@ScriptModule` for singleton
modules, `@ScriptObject` for native objects with methods, and `@ScriptValue` for
structures passed by value. The supported types are numbers, booleans,
strings, optionals, arrays, typed arrays over `Span`, `@ScriptValue`
structures as plain objects, string-backed enums as string-literal unions,
`@ScriptObject` instances, closures as JavaScript functions, and `async`
functions as promises. A thrown Swift error becomes a JavaScript `Error`, and a
JavaScript exception becomes a thrown Swift error.

A module declares the contexts it exists in: game, editor, or both. A method
marked as a command is part of the
[command surface](nucleus-engine-projects-and-editor-plan.md). For the editor
context the generator also emits a remote proxy: asynchronous methods and
streams carried over a message channel, `@ScriptValue` arguments and results
serialized, and `@ScriptObject` instances referenced by remote handles.
Synchronous methods have no remote form and are absent from the editor
context's declarations.

The generated glue implements JSI host objects through the repository's
bridge-subclass pattern: a C++ abstract base in the public header and a bridge
subclass holding `std::function` closures, released outside any lock the seam
holds. `ScriptInterfaceSyntax` parses the annotated declarations for both the
macro plugin and `script-declarations`, a repository generator that emits one
`.d.ts` per module.

Gate: round-trip tests cover every supported type, error mapping in both
directions, callbacks and promises across the JavaScript thread, and the
release of a native object after its JavaScript wrapper is collected; the
generated declarations type-check with the pinned TypeScript compiler; the
remote proxy round-trips every serializable type, stream cancellation, and
handle release over a loopback channel, and calling a synchronous method from
editor-context code fails type checking.

## Phase 2 — Move first-party React Native modules onto the binding layer

Every first-party native module that React Native code calls is declared with
the binding macros and registered with the TurboModule registry through one
adapter, so React Native resolves it like any TurboModule. The handwritten
first-party TurboModule classes and their specs are deleted, and the
`NucleusReactRuntime` declarations come from `script-declarations`.

Gate: the React Native runtime and Fabric test suites pass unchanged in
behaviour, and no first-party module retains a handwritten JSI or TurboModule
implementation.

## Phase 3 — Build the gameplay runtime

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

## Phase 4 — Reload gameplay without losing state

Gameplay bundles are built by the project tool from TypeScript. A reload
replaces the bundle between ticks: systems and TypeScript component schemas
re-register, components whose schema is unchanged keep their values, and a
changed schema migrates by field name, with new fields zeroed.

Gate: editing a system's update in a running world changes its behaviour on the
next tick with every entity's components intact, and a schema change migrates
fields by name.

## Phase 5 — Connect React Native UI to the world

A React Native application hosting a world reads it through `useWorldQuery`,
which subscribes to a query's values as of the last completed tick, and sends
commands through `useWorldCommands`. Subscriptions are updated once per tick
from the render-extraction snapshot, and UI never reads live columns. Engine
projects' native modules, declared with the binding macros, are visible to
both runtimes.

Gate: a HUD bound to a component updates once per tick without blocking the
simulation, a command sent from UI applies at the start of the next tick, and
a project module is callable from both runtimes.
