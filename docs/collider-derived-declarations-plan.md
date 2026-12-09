# Collider Derived Declarations Plan

Status: superseded by the
[Collider Go rebuild plan](collider-go-rebuild-plan.md). No phase executes.

## Invariant

Every fact about a Collider task is written once, and everything that depends
on it is derived at compile time. An action's stored properties are its
complete configuration, and each property declares its role: an identity
value, a path the action reads or writes, a raw input whose content its task
hashes, an artifact it consumes, or an output it produces. The action's
identity and filesystem effects, and its task's inputs, consumed references,
and output slots, all come from those declarations. No property an action reads
can be left out of its identity, no path it touches can be left out of its
effects, and no artifact it reads can be left out of its task's edges.

Attached macros built on swift-syntax generate the derived conformances, and
the compiler type-checks what they generate. Nothing is reflected at runtime
and nothing is generated into the source tree. A recipe stays ordinary Swift
that builds a typed graph from `let`-bound references, and Collider still has
no build-definition language: the macros remove restated facts, not code.

Identity semantics live in types. An ordered value is an `Array`. An unordered
one is a `Set` or `Dictionary` and encodes canonically, so no call site sorts.
A string that may carry a placement root says so where it is declared.
Leaving a stored property out of identity is a declaration that states its
reason beside the property.

## Current State

- 53 hand-written `encode(into:)` implementations make 275 encoder calls. 42
  actions restate their properties in a nested `Identity` struct and copy them
  across in a computed `identity`; 6 are their own identity. In both shapes, a
  property the encoder omits causes a stale reuse that no check catches.
- Each call site decides ordering and framing. Five encoders sort a collection
  before appending it, one appends environment pairs with no sequence framing,
  and `SwiftPMLowering` frames its process list by hand.
- `ActionRequirements.effects` restates paths the action's properties already
  hold. Adding one effect to a nested pipeline's requirements copies every
  requirement field (`RunWaylandNativeBuildAction`).
- Tasks restate their actions. A recipe consumes a reference and passes that
  same reference to the action. It lists `ArtifactInput`s for paths the action
  also holds, and names output slots by string for paths the action also
  writes. 61 recipe sites erase an action with `try AnyColliderAction(...)`,
  and 27 spell a component ID as a literal instead of taking it from the
  component's descriptor.
- Planning rejects a raw input inside another task's output, but never
  compares an action's read effects with its task's edges.
- Collider has no swift-syntax dependency. The root package pins swift-syntax
  604.0.0 by revision. `collider-architecture.md` still names a
  `third-party/swift-syntax` gitlink that no longer exists.

## Decisions

- **Macros, not result builders.** A result builder composes a tree of
  values. Collider's graph is a DAG whose edges are typed references that a
  recipe names with `let` and hands from one component to another. A
  builder's bindings stay local to its closure, and the builder yields one
  value. It would therefore either re-create today's artifact structs, or
  replace typed references with string lookups that fail at planning time
  instead of at compile time. Recipes keep plain Swift control flow, and
  macros derive the parts that are restated today.
- **swift-syntax 604.0.0 at its tag.** Collider's engine declares
  `exact: "604.0.0"`. That is the commit the root pins by revision, so
  SwiftPM's prebuilt swift-syntax serves the macro build wherever the
  toolchain publishes one. The root keeps its revision pin until
  swift-binary-parsing admits 604. Both move together whenever the
  toolchain's swift-syntax major version changes.
- **The macros live in the engine.** `IdentityEncoder`, `ColliderAction`, and
  `TaskBuilder` are engine types, and the `nucleus` project tool of the
  [engine projects and editor plan](nucleus-engine-projects-and-editor-plan.md)
  builds on the engine. The macro implementation is therefore the engine
  target `ColliderMacros`, and `ColliderCore` declares and exports the macros.
- **Every encoding is derived.** After Phase 2, `encode(into:)` is written by
  hand only in `IdentityEncoder`'s primitive conformances. Some types'
  identities are projections of their values: `LinuxCommand` encodes its named
  and operationally named executables alike, and a workspace is identified by
  its scheduling key. Such a type expresses the projection as an excluded
  property or as a distinct identity type. The planner's task identity
  composition stays explicit code, because it combines action identities with
  tool identities that its services resolve, not with a value's properties.
- **Property names stay out of identity bytes.** A property's name is not
  semantic configuration, so renaming a property moves no identity. Each
  derived conformance also emits a schema of its property names.
  `IdentityExplanation` uses that schema to name the property whose bytes
  differ. When a recorded identity's shape no longer matches the schema, the
  explanation reports that the action's declaration changed.
- **Identities move three times.** Phases 1, 2, and 3 each change identity
  bytes, once, in the change that completes the phase. Each move invalidates
  recorded task state, as the architecture intends for an encoding change.
  This plan follows [prebuilt native dependencies](prebuilt-native-dependencies-plan.md),
  whose fingerprints are not task identities. Each move therefore rebuilds
  Nucleus's own code, not Skia or Hermes.
- **Native dependency fingerprints are out of scope.**
  `NativeDependency.fingerprint` names published prebuilts that outlive any
  one Collider build, so it keeps its own stable encoding. It adopts neither
  `IdentityEncoder` nor these macros.
- **Tests assert behavior.** Macro tests assert the identities, effects,
  edges, and diagnostics that annotated fixtures produce. They never assert
  expansion text.

## Phase 1: swift-syntax and Derived Identity Values

Add swift-syntax 604.0.0 to `collider/engine/Package.swift` and to both
Collider `Package.resolved` files. Add the macro target `ColliderMacros`, which
depends on SwiftSyntax, SwiftSyntaxMacros, SwiftCompilerPlugin, and
SwiftDiagnostics; `ColliderCore` declares its macros with doc comments. The
launcher's source fingerprint already covers the engine's sources and both
resolved files, so a macro change refreshes the executable as any other engine
change does. Replace the gitlink rule in `collider-architecture.md` with the
swift-syntax decision above.

Rename `ColliderActionIdentity` to `IdentityEncodable`, and conform each
primitive that `IdentityEncoder` frames:

- strings and booleans;
- unsigned integers, and signed integers under a discriminator of their own;
- `FilePath`, through the placement map;
- `ArtifactDigest`;
- `Optional`;
- `Array`, in order;
- `Set` and `Dictionary`, ordered by each element's or key's encoded bytes;
- enumerations backed by `String` raw values.

`@IdentityRecord` derives `encode(into:)` for a struct from its stored
properties, in declaration order. For an enumeration it derives the encoding
from the case name and the associated values. Two property attributes adjust
the derivation:

- `@IdentityExcluded("reason")` leaves a property out of identity and requires
  a non-empty reason.
- `@PlacementCanonicalized` encodes a string, or each string in a collection,
  through the placement map, which command arguments and environment values
  need.

The macro rejects a property whose type is not `IdentityEncodable`, with a
diagnostic that names the property.

Derive every shared identity value: `LinuxCommand` and
`LinuxCommandPipeline`, the download specification, `SDKPackageTree`, the
SwiftPM lowering identities, and the engine's test fixtures. A collection
whose order is not semantic becomes a `Set` or `Dictionary`, or is normalized
where it is constructed; for example, download media types are lowercased
once. The executable resolution that `LinuxCommand` collapses becomes an
excluded property. Actions keep their hand-written encoders until Phase 2
deletes them.

Measure a cold launcher refresh on both hosted roles and on the developer
machines, with and without SwiftPM's swift-syntax prebuilts (Swift 6.4 enables
them by default). A role whose toolchain publishes no prebuilt for 604.0.0
restores the launcher's scratch from the Actions cache. That cache is keyed by
the toolchain version and Collider's resolved files, so a CI job compiles
swift-syntax only when that closure changes.

Gate: both Collider packages' tests pass on both roles. Tests over annotated
fixtures show that:

- changing any property that is not excluded changes the identity, and
  changing an excluded one does not;
- `Set` and `Dictionary` contents encode identically whatever their insertion
  order;
- a placement-canonicalized string encodes identically from two checkout
  locations;
- the macro rejects a property whose type is not encodable, and an empty
  exclusion reason.

A cold refresh on each hosted role compiles no swift-syntax source. The
measured refresh costs are recorded here.

## Phase 2: Actions Declare Each Property Once

`@ColliderAction("kind")` makes an action its own identity. It derives
`encode(into:)` from every stored property, as `@IdentityRecord` does, and
declares the action's `kind`. Its `behaviorRevision:` argument replaces
today's `appendBehaviorRevision` calls, for actions whose behavior changed
while their inputs did not. Delete the `Identity` associated type, every
nested `Identity` struct, and every computed `identity` copy. A constant that
decides an action's output, such as `AssembleSDKReleaseAction.repository`,
becomes a stored property with a default value, which puts it in identity like
any other property.

`@Effect(access, scope)` derives the action's filesystem effects in the
existing `ActionEffect` vocabulary. It applies to:

- a stored path, or a collection of paths;
- an artifact or executable reference;
- an `IdentityEncodable` value that declares effects of its own, such as
  `LinuxCommandPipeline` or `AssembleSDKReleaseAction.Binary`.

A `FilePath` property that has neither `@Effect` nor `@IdentityExcluded` does
not compile, so every path an action names reaches the scheduler's claims.
`ActionRequirements` keeps the tools, lane, network access, execution
platform, and artifact target. Of the effects, it keeps only those that no
property holds, such as ELF staging's read of `/`. `AnyColliderAction`
combines them with the derived effects. In `RunWaylandNativeBuildAction`, the
copy of its pipeline's requirements becomes one `@Effect` property beside the
pipeline's own effects.

An action's environment becomes an `ActionEnvironment` value. Its identity is
its recorded entries, as `IdentityEnvironment.recorded` defines them, so the
action's identity carries the environment and the planner stops encoding it
separately. `IdentityExplanation` names the property whose bytes differ, using
each action's schema.

Gate:

- No `encode(into:)` is hand-written outside `IdentityEncoder`'s primitive
  conformances, and no action lists an effect that one of its properties holds.
- Tests over fixture actions show that every property moves identity unless it
  is excluded, and that every `@Effect` property produces its claim.
- On both roles, `collider verify all --dry-run` plans the same tasks with the
  same claims as before the phase. The only exceptions are paths that no
  effect declared before, and each of those is recorded here.
- Protected main's sweep passes.

## Phase 3: Tasks Derive Their Edges From Their Actions

`ActionTask<Action>` replaces `TaskBuilder.build(action:)` for every task that
runs an action. It takes the task's ID, component, action, locks, and
assessment policy, and derives everything else from the action's properties:

- `@Consumes` on an artifact or executable reference makes the reference a
  consumed edge and a read effect.
- `@Input(kind)` on a path names the `ArtifactInput` kind the task hashes the
  path as, and implies the path's read effect.
- `@Output(validation)` and `@ExecutableOutput` on a path declare an output
  slot named by the property, and by its index within a collection, along with
  its write effect.

An `ActionTask` returns typed references by key path. For example,
`generation.output(\.generatedOutputDirectories)` is the
`[ArtifactReference]` the Wayland generation task produces, and an
`@ExecutableOutput` property returns an `ExecutableReference` the same way.

Some slots are files inside a directory the action writes, such as the
Wayland SDK's headers and libraries. The task declares those with
`output(_:path:validation:)`, and planning rejects any slot outside every
directory the action writes.

An action task consumes exactly the references its properties hold. A
reference that a command reads, like the Linux host's environment record or
sysroot, becomes a property of that command. `TaskBuilder` remains for tasks
that run no action: SwiftPM product and test requirements, and aggregation
roots. `AnyColliderAction` becomes internal to the engine.

Planning extends its raw-input check to effects. A read effect inside another
task's output requires a consumed reference to that producer, or an ordering
edge after it. An action that declares a broad root where it reads specific
paths has that effect narrowed in this phase.

Gate:

- No recipe constructs `AnyColliderAction` or calls `consume` for an action
  task.
- No output slot is named by a string literal, except slots inside a
  directory the action writes.
- Planner tests show that an undeclared read of another task's output fails
  planning, and so does an output slot outside every directory the action
  writes. Each failure names both tasks.
- Protected main's sweep passes.

## Phase 4: Recipes Build Through Component Scopes

`RecipeContext.scope(descriptor)` returns a `ComponentScope` that carries the
component's ID, root, and cache paths. Tasks and storage declarations created
through a scope take their component and owner from it, so recipes stop
restating them. Delete the component ID literals outside descriptors. Each
recipe keeps returning one typed artifacts struct, and `ComponentRegistry`
keeps its typed stages; those structs are the graph's named edges between
components.

Values take ownership of the parameters that recipes now pass along by hand.
For example, a native build's source, SDK, builder, target, workspaces, and
environment become one value whose methods produce its commands. Wayland's
three `nativeCommand` calls, the Skia builds, and the React Native native
builds all show this pattern today. Task IDs stay explicit strings, because
they are CLI selectors and the keys of run records.

Gate:

- Recipe tests and `ComponentRegistryTests` pass, and what they assert is
  unchanged.
- No task or storage declaration in a recipe names its own component.
- Protected main's sweep passes.
- `collider-architecture.md` states this plan's invariant and its rules:
  identity and effects are derived from declarations, every property declares
  a role, unordered values are unordered by type, every exclusion states its
  reason, and a task's edges come from its action. This plan is then complete.
