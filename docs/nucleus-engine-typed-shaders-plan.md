# Nucleus engine typed shaders plan

Status: active.

## Invariant

Engine projects author materials, post effects, and visual compute in
TypeScript, with the same types and reload as the rest of their code.
TypeScript declares GPU work; the engine executes it.

- **One schema system.** A schema of fixed-size numeric fields declares a GPU
  buffer element and a shader structure at once. The engine derives the CPU
  layout and the GPU layout from it, so an `ArrayBuffer` of elements written
  from TypeScript or Swift uploads to a GPU buffer with no conversion, and a
  layout mismatch is a type error.
- **Shader functions are TypeScript** in a typed subset, marked for the GPU and
  type-checked with the project. The project's build translates them to Slang, and
  the engine's shader pipeline compiles that Slang to SPIR-V and MSL with
  reflection, exactly as it compiles the engine's own shaders. Engine rendering
  has no WebGPU, no WGSL, and no second shader stack; applications reach
  WebGPU and TypeGPU through Phase 5 of the
  [NitroUI SDK plan](nitro-ui-sdk-plan.md), outside the engine.
- **Declarative GPU work.** TypeScript declares materials, post effects, and
  compute passes with their typed resource bindings. The engine places them in
  its frame graph, owns every GPU resource, and records every command.
  TypeScript never records commands, holds a GPU resource, or calls the GPU per
  draw.
- **Shaders compile at build time.** Development builds recompile an edited
  shader and replace its pipeline between frames; exported games contain only
  compiled shaders.

The UI's custom shaders remain Skia runtime effects; this plan covers engine
rendering only. It requires Slang from Phase 6 of the
[engine core plan](nucleus-engine-core-plan.md) and the engine objects of
Phase 1 of the [engine scripting plan](nucleus-engine-scripting-plan.md).

## Phase 1 — Derive GPU layouts from schemas

A schema is declared in TypeScript with scalar, vector, and matrix fields,
nested schemas, and fixed-size arrays. The engine derives its layouts under
Slang's structured-buffer and constant-buffer rules: field offsets, strides,
and alignment for each use, with the matching Slang structure and typed views
that read and write elements in an `ArrayBuffer`. A Swift structure declared
for the same schema derives the same layouts, and the two declarations are
checked against each other when the schema registers.

Gate: for every field type and nesting, the derived layouts equal the layouts
Slang reflection reports for the generated structures, and an `ArrayBuffer` of
elements written from TypeScript uploads to a structured buffer and reads back
field for field on Metal and on the Linux `gpu-headless` lane.

## Phase 2 — Translate TypeScript shader functions to Slang

The engine's TypeScript package defines the shader subset: numeric scalars,
vectors, and matrices; schema structures; fixed-size arrays; control flow
without closures, recursion, or dynamic allocation; calls to other shader
functions; and the engine's shader intrinsics. A function opts in with a
`'use gpu'` directive. `shader-translate`, run by the project's build, type-checks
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
bindings, and its dispatch size. Buffers are engine objects of a schema, filled
from `ArrayBuffer`s at the frame's upload stage or written only by passes. The
frame graph schedules the pass and derives its barriers.

Gate: a TypeScript particle system simulates 1,000,000 particles in a compute
pass and renders them as instances on both backends with no JavaScript per
frame.

## Phase 4 — Declare materials and post effects

TypeScript declares a material as a surface function evaluated inside the
renderer's material pass, with typed parameters set per instance through
material objects and bindings, and a post effect as a full-screen function
placed at a named point of the post chain. The renderer's lighting, shadows,
and transparency apply to TypeScript materials as they do to built-in ones.

Gate: a TypeScript material and a TypeScript post effect render the golden
scene within the parity thresholds of their built-in equivalents on both
backends.

## Phase 5 — Reload shaders in development builds

A development build watches shader sources. An edit retranslates and recompiles
the changed functions, and the engine replaces the affected pipelines between
frames. A failed compile keeps the previous pipeline and reports the error at
its TypeScript source location.

Gate: editing a material in a running development build changes the next
frame, and introducing a compile error leaves the running pipeline intact and
reports the error's TypeScript line.
