# Nucleus engine typed shaders plan

Status: active.

## Invariant

Engine projects author materials, post effects, and visual compute in
TypeScript, with the same types, lint, and reload as their gameplay. TypeScript
declares GPU work; the engine executes it.

- **One schema system.** A schema of fixed-size numeric fields declares a
  component, a GPU buffer element, and a shader structure at once. The engine
  derives the CPU layout and the GPU layout from it, so a component column
  uploads to a GPU buffer with no conversion and a layout mismatch is a type
  error.
- **Shader functions are TypeScript** in a typed subset, marked for the GPU and
  type-checked with the project. The project tool translates them to Slang, and
  the engine's shader pipeline compiles that Slang to SPIR-V and MSL with
  reflection, exactly as it compiles the engine's own shaders. Engine rendering
  has no WebGPU, no WGSL, and no second shader stack; applications reach
  WebGPU and TypeGPU through Phase 8 of the
  [React Native SDK plan](react-native-sdk-plan.md), outside the engine.
- **Declarative GPU work.** TypeScript declares materials, post effects, and
  compute passes with their typed resource bindings. The engine places them in
  its frame graph, owns every GPU resource, and records every command.
  TypeScript never records commands, holds a GPU resource, or calls the GPU per
  draw.
- **Visual results only.** GPU results differ between devices and a headless
  server has no GPU, so nothing a shader computes reaches gameplay state. Only
  rendering consumes it.
- **Shaders compile at build time.** Development builds recompile an edited
  shader and replace its pipeline between frames; exported games contain only
  compiled shaders.

The UI's custom shaders remain Skia runtime effects; this plan covers engine
rendering only. It requires Slang from Phase 6 of the
[engine core plan](nucleus-engine-core-plan.md) and the TypeScript component
schemas from Phase 1 of the
[engine scripting plan](nucleus-engine-scripting-plan.md).

## Phase 1 — Derive GPU layouts from schemas

Component schemas gain GPU layout derivation under Slang's structured-buffer
and constant-buffer rules: the engine computes field offsets, strides, and
alignment for each use, and generates the matching Slang structure. Vector and
matrix field types join the scalar types schemas already support. Swift
`@Component` structures derive the same layouts, and the Swift and TypeScript
declarations of one schema are checked against each other at registration.

Gate: for every field type and nesting, the derived layouts equal the layouts
Slang reflection reports for the generated structures, and a component column
uploaded to a structured buffer reads back field for field on Metal and on the
Linux `gpu-headless` lane.

## Phase 2 — Translate TypeScript shader functions to Slang

The engine's TypeScript package defines the shader subset: numeric scalars,
vectors, and matrices; schema structures; fixed-size arrays; control flow
without closures, recursion, or dynamic allocation; calls to other shader
functions; and the engine's shader intrinsics. A function opts in with a
`'use gpu'` directive. `shader-translate`, run by the project tool, type-checks
the subset with the pinned TypeScript compiler and emits Slang with source
locations that map compiler errors back to the TypeScript lines. The
translator's front end is evaluated against TypeGPU's build-time function
transform before it is written, and adopted if its license and syntax tree fit
Slang emission.

Gate: a conformance suite of shader functions translates, compiles through the
engine pipeline for both backends, and computes the expected results in compute
tests; every construct outside the subset is rejected at its TypeScript source
location.

## Phase 3 — Declare compute passes and buffers

TypeScript declares a compute pass with a shader function, its typed buffer
bindings, and its dispatch size from a component query's count. Buffers bound
to a component query are filled from its columns after the tick's render
extraction. The frame graph schedules the pass and derives its barriers.

Gate: a TypeScript particle system simulates 1,000,000 particles in a compute
pass and renders them as instances on both backends, and the world-state hash
stays independent of the pass's output.

## Phase 4 — Declare materials and post effects

TypeScript declares a material as a surface function evaluated inside the
renderer's material pass, with typed parameters bound per instance from
components, and a post effect as a full-screen function placed at a named point
of the post chain. The renderer's lighting, shadows, and transparency apply to
TypeScript materials as they do to built-in ones.

Gate: a TypeScript material and a TypeScript post effect render the golden
scene within the parity thresholds of their built-in equivalents on both
backends.

## Phase 5 — Reload shaders in development builds

The project tool watches shader sources. An edit retranslates and recompiles
the changed functions, and the engine replaces the affected pipelines between
frames. A failed compile keeps the previous pipeline and reports the error at
its TypeScript source location.

Gate: editing a material in a running development build changes the next
frame, and introducing a compile error leaves the running pipeline intact and
reports the error's TypeScript line.
