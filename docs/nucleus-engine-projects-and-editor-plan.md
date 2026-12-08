# Nucleus engine projects and editor plan

Status: active.

## Invariant

A game made with `NucleusEngine` is an engine project: a directory a licensee
creates, builds, runs, and ships with the engine's released tools and no
Nucleus checkout. The tools are the engine's closed tier and the runtime its
source-available tier under the
[engine product boundary plan](nucleus-engine-product-boundary-plan.md). A
project contains:

- `project.json`: the project's name, entry scene, and export targets;
- `scripts/`: TypeScript gameplay and React Native UI;
- `scenes/` and `prefabs/`: scenes and prefabs as text, which the editor writes
  back byte for byte when nothing changed;
- `assets/`: source assets;
- `native/`: an optional Swift package of project modules, depending on
  `NucleusEngine` through the engine release, `nucleus.engine`;
- `editor/`: optional React Native editor extensions;
- `tests/`: scenario tests and their recorded inputs and goldens.

An addon has the same layout with `addon.json` in place of `project.json` and
no entry scene. Projects depend on addons; anything a project may contain, an
addon may ship.

The `nucleus` command-line tool is the complete interface to a project:
creating, building, running, testing, inspecting, and exporting it. It is built
on Collider's engine libraries, so project builds are task graphs with
content-addressed caching and discovered inputs, but it is not Collider: it
runs natively on the developer's host, keeps a project-scoped store, uses no
containers, and never needs a Nucleus checkout.

Agents and people share one command surface. Every operation on a project or a
running world (creating and editing entities, applying prefabs, baking,
running scenarios) is a declared command with typed arguments and results. The
editor's menus and palette, the `nucleus` subcommands, the `nucleus mcp`
server, and the generated agent skill are all generated from those
declarations, including the commands addons declare, so nothing a person can do
in the editor is unavailable to an agent. Every command is journaled with its
author, and undo replays the journal's recorded component writes.

The editor is a NucleusUI application and a client of the `nucleus` tool, as
the [Collider UI](collider-ui-plan.md) is of `collider`. It never builds,
cooks, or exports anything itself, and it never runs project code. A project's
world always runs in its project runtime: the engine binary with the project's
native modules linked in, which `nucleus` builds. The editor hosts that runtime
as a separate process, shows its frames through a shared GPU texture, and
drives it over the inspector channel, so project components, systems, and render
pipelines behave in the editor exactly as in the game, and a crash in project
code leaves the editor running.

A project builds with the toolchain the engine release pins: the Swift
toolchain, Bun, and Metro, with the Hermes compiler the SDK carries, which
bundles scripts under the contract of the
[React Native SDK plan](react-native-sdk-plan.md). Exported games run the same
engine binary as development builds, with the inspector channel and reload
disabled.

## Phase 1 — Make Collider's engine libraries consumable by the project tool

The libraries of `collider/engine` that a host-only build needs (task graph,
planning, content-addressed store, discovered inputs, run records) become the
products of `collider-engine`, a generated package that protected main
publishes beside `nucleus-sdk` from the same revision and that the engine
repository depends on. Anything they assume about the Nucleus checkout or the
Linux sandbox moves into Collider's own package.

Gate: Collider's host test suites pass, and a fixture tool graph that
resolves the published `collider-engine` and builds on it alone runs, caches,
and reuses tasks in a temporary store.

## Phase 2 — Build the project format and the `nucleus` tool

The engine repository's `tools/nucleus` is the tool's executable. `nucleus new`
creates a project from a template; `nucleus build` compiles the project's
native package against the engine release, which Phase 4 of the boundary plan
delivers with this phase, cooks its assets through the engine's asset APIs,
compiles its shaders, and bundles its scripts with Metro into Hermes bytecode;
`nucleus run` builds and launches a development build. `project.json` and the
scene and prefab formats are `Codable` engine types. The tool provisions the
pinned toolchain on first use for its engine version and records what it uses
in the project's lock file.

Gate: on a Mac with no Nucleus checkout, `nucleus new` followed by `nucleus run`
opens a window showing the template scene; an unchanged rebuild reuses every
task; editing one asset re-cooks only that asset.

## Phase 3 — Generate the command surface

Commands are declared in Nitro specs, as Phase 4 of the
[Nitro plan](nitro-plan.md) provides: a command is a method marked as a
command, with structure arguments and result and the contexts it runs in. A command changes the world
only through world commands, so the world journal records its component writes
and its undo needs no hand-written inverse. `nucleus` generates from the
project's and its addons' declarations:

- `nucleus` subcommands with JSON input and output;
- `nucleus mcp`, a Model Context Protocol server over standard input and
  output that the agent's client launches, exposing every command as a tool;
- the agent skill, describing the commands, the project layout, and the
  verification loop;
- the editor's registration of every command in the command registry of the
  [NucleusUI desktop foundations plan](nucleus-ui-desktop-foundations-plan.md),
  so the editor's menus, palette, and user keymaps reach project commands as
  they reach its own.

A running development build serves the commands over the inspector channel, a
Unix socket in the project's state directory readable only by the developer.

Gate: one declared command appears with the same schema as a `nucleus`
subcommand, an MCP tool, a skill entry, and an editor palette entry; invoking
it through each changes the world identically; undo restores the prior world
state exactly.

## Phase 4 — Give agents a verification loop

- `nucleus play --headless --frames <n> --seed <s>` runs a project without a
  window and writes world-state dumps, frame captures, and Tracy timings with a
  JSON summary.
- Scenario tests in `tests/` drive a world deterministically: they advance
  frames, send input and commands at chosen frames, wait on conditions, and
  assert on components and events. `nucleus test` runs them headless, faster
  than real time, in parallel processes, and over seed and parameter sweeps.
- Time travel and causal queries use the world journal of engine core Phase 5:
  `nucleus inspect --at-tick <n>` re-simulates to a tick, and `nucleus why
  <entity>.<component> --tick <n>` reports the systems that wrote the value,
  the inputs and events they read, and the commands behind them.
- Captures carry an entity-ID buffer. A pixel query names the entity at a
  point, captures can be annotated with entity labels and bounds, camera
  commands frame a capture, and perceptual image diffs attribute their changed
  regions to entities.

Gate: a headless run with a fixed seed reproduces identical world-state dumps
and captures; a scenario suite runs in parallel with results identical to a
serial run; `nucleus why` names the system and input behind a component change
in the template project; a pixel query on a capture returns the entity drawn
there.

## Phase 5 — Build the editor shell

The editor shell builds on the workspace windows of Phase 5 of the
[Nucleus code editor plan](nucleus-code-editor-plan.md): the viewport,
hierarchy, inspector, and asset browser are pane items beside code editors and
terminals. The editor opens a project, builds its runtime through `nucleus`, and launches
it in editor mode with no window. The runtime renders the viewport into a
shared texture (an IOSurface on macOS, a DMA-BUF on Linux) synchronized by a
shared fence, which the editor shows in an `ExternalImageView`; the editor
forwards viewport input and camera control over the inspector channel. The
texture and fence cross processes as platform objects: on Linux as file
descriptors over the inspector channel's Unix socket, and on macOS as Mach
ports and XPC objects (`IOSurfaceCreateMachPort`, `MTLSharedEventHandle`),
which a Unix socket cannot carry, so this phase also establishes a macOS
channel for them between the editor and the runtime it launches. Gizmos
render as an editor overlay pass inside the runtime, so they depth-test
against the scene; 2D annotations draw in NucleusUI from the camera the
runtime publishes. Beside the viewport sit a hierarchy, an inspector generated
from component schemas, and an asset browser over the project's cooked
outputs. Edit mode pauses the world; play mode snapshots it, runs it, and
restores the snapshot when stopped. A native change rebuilds and relaunches the
runtime and restores the edit-mode snapshot.

Gate: the editor opens the template project, plays and stops it with the world
restored exactly, and edits a component value that persists to the scene file;
a project-registered render pipeline renders in the viewport; killing the
runtime leaves the editor running and relaunches it with the scene intact.

## Phase 6 — Launch and reload builds from the editor

Launch runs the same project runtime as the viewport, built through `nucleus
run`, as a separate process in its own window, connected to the editor through
the inspector channel. Script changes reload into the launched game through
Phase 2 of the [scripting plan](nucleus-engine-scripting-plan.md) and shader
changes through Phase 5 of the
[typed shaders plan](nucleus-engine-typed-shaders-plan.md); the editor
triggers those reloads without restarting the game.

Gate: a script edit reaches the launched game on its next tick with its world
intact, and a crash of the launched game leaves the editor running.

## Phase 7 — Build scene editing

Transform gizmos, selection, prefab instancing and overrides, undo and redo,
and multi-object editing. Every edit is a change to the text scene format, so
an edit made by an agent in the file and one made in the editor are the same
change.

Every edit is a journaled command. While the editor is open, agent commands
reach the live runtime rather than the files behind it and appear in an agent
changes panel, grouped with the agent's stated intent, previewable in the
viewport, and accepted or reverted group by group; with the editor closed, the
same commands edit the text files.

Gate: an editor session that changes nothing writes no bytes; a scene edited in
the editor round-trips through an agent's text edit and back without loss; an
agent command group made while the editor is open appears in the agent changes
panel and reverts exactly.

## Phase 8 — Extend the editor from projects

Projects and addons add inspectors, panels, and tools to the editor in React
Native. Their JavaScript runs in the editor's own Hermes runtime, which reaches
native code only through generated remote bindings: a call to a native module
declared for the editor context becomes a typed message over the inspector
channel, runs in the project runtime, and resolves as a promise; streams arrive
as async iterators, and cancelling one cancels the Swift task. Only
`@ScriptValue` values cross the channel; native objects are referenced by
remote handles whose objects the runtime releases when the editor drops them.
Remote bindings are asynchronous only, so the generated editor declarations
omit synchronous bindings and calling one is a type error. When the runtime
restarts, pending calls reject and extensions show their error state.

Gate: a project-defined inspector edits its component through a native module
and a project-defined tool runs from the editor's palette; killing the runtime
mid-call rejects the call and leaves the editor running.

## Phase 9 — Build addons

`project.json` lists addons by exact source, a Git URL and revision, and the
project's lock file records their content digests. `nucleus` resolves and
fetches addons on the host; resolution is the only network access. An addon's
native package becomes a Swift package dependency of the generated runtime
package, its scripts become Metro workspace packages, and its assets cook with
the project's. Nothing loads dynamically: every project builds its own runtime.

An addon contributes through the engine's registries: components, systems,
script modules and commands, render passes and pipelines, shaders, asset
importers and generators, prefabs, templates, and editor extensions. `nucleus`
generates one registration function per project from its lock file, in lock
order. Every contribution declares where it runs (simulation, client, editor, or
cook) and the build enforces it: simulation contributions follow the
determinism rules and enter server builds, client contributions leave headless
and server builds, and editor and cook contributions never ship in exported
games. An asset generator's output is committed as a source asset with the
generator, model, prompt, and seed recorded beside it, so cooking stays
reproducible.

Addons are released independently of the engine, so `addon.json` declares the
range of `NucleusEngine` versions it supports and resolution refuses an
incompatible set. Addons build from source, so compatibility is source API
only. Updating an addon shows its source diff before the lock file changes. An
addon carries its own tests and sample project; `nucleus test` in an addon
generates a host project and runs them headless.

Gate: a project using two addons (one contributing a simulation system, a
command, and an editor panel; the other a render pass and an asset importer)
builds, runs, and tests; their command appears in the MCP server and the
palette; a server export contains the simulation system and neither the render
pass nor the panel; an addon declaring an incompatible engine range is refused
at resolution.

## Phase 10 — Export games

`nucleus export --target macos-arm64` produces a signed, notarized
application bundle, and `--target linux-x86_64` produces Linux packages
through Collider's Linux packaging library, `LinuxPackageAssembly`, which
moves into `collider-engine` with this phase. Each contains the engine binary,
the project's and its addons' game modules, the Hermes bytecode bundles, the
cooked asset packs, and the third-party notices of everything it links, and
nothing that development builds, the editor, or cooking alone need. A server
export contains only simulation contributions and runs headless.

Gate: an exported game runs on a clean macOS install and on a clean Ubuntu
26.04 install with no developer tools present.

## Phase 11 — Publish the tool and the editor

Each engine release publishes the `nucleus` tool and the editor as signed
artifacts for macOS and Linux, built by the engine repository's CI from the
release's revision, packaged by the export of Phase 10 with the third-party
notices of everything they contain, and served to licensees from the
engine registry of the
[engine product boundary plan](nucleus-engine-product-boundary-plan.md).

Gate: installing the published artifacts on a clean machine creates, runs, and
exports the template project.

## Phase 12 — Move Cutaway and Homo Infinitus onto projects

The Cutaway sample becomes an engine project in the engine repository's
`samples/`, built by `nucleus`. Homo Infinitus becomes an engine project in
its own repository, built with the published tool.

Gate: Cutaway's tests pass and it runs when built as a project, and Homo
Infinitus builds, runs, and exports with the published tool and engine release.
