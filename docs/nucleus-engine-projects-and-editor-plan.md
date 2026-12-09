# Nucleus engine projects and editor plan

Status: active.

## Invariant

A game made with `NucleusEngine` is an engine project: a NitroUI
application a licensee creates, builds, runs, and ships with the engine's
released tools and no Nucleus checkout. The tools are the engine's closed tier
and the runtime its source-available tier under the
[engine product boundary plan](nucleus-engine-product-boundary-plan.md). A
project contains:

- `project.json`: the project's name, engine release, addons, and export
  targets;
- `src/`: the application's TypeScript: its React components, its NitroUI
  UI, and plain TypeScript;
- `assets/`: source assets, which the build cooks;
- `native/`: an optional Swift package of the project's Nitro modules in Swift
  or C++, depending on `NucleusEngine` through the engine release,
  `nucleus.engine`;
- `tests/`: TypeScript tests and capture goldens.

Levels and scenes are React components in `src/`, written with the
[engine scripting plan](nucleus-engine-scripting-plan.md)'s components or its
objects; there is no scene or prefab format. An addon has the same layout with
`addon.json` in place of `project.json`. Projects depend on addons; anything a
project may contain, an addon may ship.

The `nucleus` command-line tool is the complete interface to a project:
creating, building, running, testing, and exporting it. It is built on
Collider's engine libraries, so project builds are task graphs with
content-addressed caching and discovered inputs, but it is not Collider: it
runs natively on the developer's host, keeps a project-scoped store, uses no
containers, and never needs a Nucleus checkout. Agents work through the same
tool and the same files as people: every subcommand reports JSON with
`--format json`, and the engine release carries an agent skill describing the
project layout, the tool, and the engine's TypeScript and Swift API.

The editor is a NucleusUI application and a client of the `nucleus` tool, as
the [Collider UI](collider-ui-plan.md) is of `collider`. It never builds,
cooks, or exports anything itself, and it never runs project code. A project
always runs in its project runtime: the engine binary with the project's
native modules linked in and its JavaScript bundle, which `nucleus` builds.
The editor hosts that runtime as a separate process in development mode,
shows its windows through shared GPU textures, and controls it over the editor
channel, so the game behaves in the editor exactly as it does when launched,
and a crash in project code leaves the editor running. The editor edits
source: its hierarchy is the running application's React tree, and an edit in
its inspector or viewport is an edit to the `.tsx` source that Fast Refresh
applies.

A project builds with the toolchain the engine release pins: the Swift
toolchain, Bun, and NitroUI's bundler, with the Hermes compilers the SDK
carries, which bundle the application under the contract of the
[NitroUI SDK plan](nitro-ui-sdk-plan.md). Exported games run the same engine
binary as development builds, with the editor channel and Fast Refresh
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
compiles its shaders, and bundles its application with NitroUI's bundler into
Hermes bytecode and a compiled framework; `nucleus run` builds and launches a
development build connected to NitroUI's dev server. `project.json` is a
`Codable` engine type. The tool provisions the pinned toolchain on first use
for its engine version and records what it uses in the project's lock file. The
agent skill lands with the tool.

Gate: on a Mac with no Nucleus checkout, `nucleus new` followed by `nucleus run`
opens a window showing the template project's `EngineView`; an unchanged
rebuild reuses every task; editing one asset re-cooks only that asset; editing
a component reaches the running game through Fast Refresh.

## Phase 3 — Run headless, capture, and test

- `nucleus run --headless --frames <n>` runs the application with every window
  offscreen on a fixed clock: each frame's `FrameInfo` advances by a fixed
  delta, independent of wall time. It writes frame captures and Tracy timings
  with a JSON summary.
- In development builds, a bundler plugin annotates each JSX element with
  its source file, line, and column, and
  `@nucleus-engine/react` attaches that annotation to the objects a component
  creates.
- Captures carry an entity-ID buffer. A pixel query names the entity at a
  point and the source element that created it, captures can be annotated with
  entity labels and bounds, and perceptual image diffs attribute their changed
  regions to entities.
- `nucleus test` runs the native package's Swift tests, the project's
  TypeScript tests under Bun's test runner, and capture tests: a headless run
  to a frame whose capture is compared against its golden by perceptual
  difference.

Gate: a headless run of the template project reproduces identical captures; a
pixel query on a capture returns the entity drawn there and the source element
that created it; a capture test fails on a changed material and names the
entity whose pixels changed; Swift, TypeScript, and capture tests report
through one JSON summary.

## Phase 4 — Build the editor shell

The editor shell builds on the workspace windows of Phase 5 of the
[Nucleus code editor plan](nucleus-code-editor-plan.md): the viewport, scene
view, hierarchy, inspector, and asset browser are pane items beside code
editors and terminals. The editor opens a project, builds its runtime through
`nucleus`, and launches it in development mode with its windows offscreen.
Each application window renders into a shared texture (an IOSurface on macOS,
a DMA-BUF on Linux) synchronized by a shared fence, which the editor shows in
an `ExternalImageView` as a viewport and to which it forwards input over the
editor channel. The texture and fence cross processes as platform objects: on
Linux as file descriptors over the editor channel's Unix socket, and on macOS
as Mach ports and XPC objects (`IOSurfaceCreateMachPort`,
`MTLSharedEventHandle`), which a Unix socket cannot carry, so this phase also
establishes a macOS channel for them between the editor and the runtime it
launches.

A scene view is an editor view onto one of the application's engines: the
runtime adds a view with an editor camera to that engine, as Phase 2 of the
scripting plan lets any view, and renders gizmos in it as an overlay pass
depth-tested against the scene; 2D annotations draw in NucleusUI from the
camera the runtime publishes. Clicking in the scene view selects the entity
under the cursor and its source element.

The hierarchy is the application's React tree, read through the React
DevTools client of Phase 1 of the
[engine developer tools plan](nucleus-engine-devtools-plan.md), which lands
with this phase; selecting an element highlights the entities it created. The inspector
shows the selected element's props, and the asset browser lists the project's
cooked outputs. Pausing stops every engine's frame loop while its views keep
their last frame; restarting reloads the bundle. A native change rebuilds and
relaunches the runtime.

Gate: the editor opens the template project and shows its window and a scene
view of its engine; a model is selected by clicking it and by its hierarchy
element, and each selection shows the other; pausing stops the game's frame
listeners and resuming continues them; a project render pass draws in both the
viewport and the scene view; killing the runtime leaves the editor running and
relaunches it.

## Phase 5 — Launch and reload builds from the editor

Launch runs the project runtime built through `nucleus run` as a separate
process in its own windows. Source edits reach the viewport's runtime and
every launched game through NitroUI's Fast Refresh, which keeps the state of
edited components, and shader edits through Phase 5 of the
[typed shaders plan](nucleus-engine-typed-shaders-plan.md); the editor
triggers shader reloads without restarting the game.

Gate: a component edit reaches the launched game with its React state intact,
a shader edit changes its next frame, and a crash of the launched game leaves
the editor running.

## Phase 6 — Edit scenes in source

Gizmos and the inspector edit source. Moving, rotating, or scaling a selected
object, or changing a prop in the inspector, rewrites that prop's literal at
the element's annotated location, found in the tree-sitter syntax tree of the
code editor's buffer for the file. The edit is one transaction in that
buffer's undo history, and Fast Refresh applies it. A prop whose value is not
a literal (a variable, an expression, or a spread) is read-only in the
inspector, which opens its source on request. Dropping an asset onto the scene
view inserts an element for it into the selected element's component, and
editing several selected elements changes each one's literal in one
transaction.

Agents edit the same source files, so an agent's edit and an editor edit are
the same kind of change, and both are reviewed in the code editor's changes
view.

Gate: dragging a model with the gizmo rewrites exactly its position literal,
and Fast Refresh shows the change without remounting the component; undo in
the code editor restores both the source and the scene; a non-literal prop is
read-only; an editor session that changes nothing writes no bytes.

## Phase 7 — Build addons

`project.json` lists addons by exact source, a Git URL and revision, and the
project's lock file records their content digests. `nucleus` resolves and
fetches addons on the host; resolution is the only network access. An addon's
native package becomes a Swift package dependency of the generated runtime
package, its TypeScript becomes a workspace package, and its assets cook with
the project's. Nothing loads dynamically: every project builds its own runtime.

An addon contributes Nitro modules and TypeScript, which run in the game;
assets; and asset importers and generators, which run only while cooking and
never ship in exported games. Its native modules extend engines through the
engine's Swift API, as a project's do. An asset generator's output is
committed as a source asset with the generator, model, prompt, and seed
recorded beside it, so cooking stays reproducible.

Addons are released independently of the engine, so `addon.json` declares the
range of `NucleusEngine` versions it supports and resolution refuses an
incompatible set. Addons build from source, so compatibility is source API
only. Updating an addon shows its source diff before the lock file changes. An
addon carries its own tests and sample project; `nucleus test` in an addon
generates a host project and runs them headless.

Gate: a project using two addons (one contributing a native module with its
React components, the other an asset importer and a render pass) builds, runs,
and tests; an exported game contains neither the importer nor anything else
only cooking uses; an addon declaring an incompatible engine range is refused
at resolution.

## Phase 8 — Export games

`nucleus export --target macos-arm64` produces a signed, notarized
application bundle, and `--target linux-x86_64` produces Linux packages
through Collider's Linux packaging library, `LinuxPackageAssembly`, which
moves into `collider-engine` with this phase. Each contains the engine binary,
the project's and its addons' native modules, the Hermes bytecode bundle, the
cooked asset packs, and the third-party notices of everything it links, and
nothing that development builds, the editor, or cooking alone need. Beside
each export, a symbols archive keyed by the export's build identifiers holds
its debug symbols (dSYM bundles on macOS, separate DWARF files on Linux) and
the source map of its Hermes bytecode, so a crash or a JavaScript error from
a player's machine symbolicates to source lines; reporting crashes is the
game's choice.

Gate: an exported game runs on a clean macOS install and on a clean Ubuntu
26.04 install with no developer tools present, and a native crash and a
JavaScript error it raises symbolicate against its archive to their source
lines.

## Phase 9 — Publish the tool and the editor

Each engine release publishes the `nucleus` tool and the editor as signed
artifacts for macOS and Linux, built by the engine repository's CI from the
release's revision, packaged by the export of Phase 8 with the third-party
notices of everything they contain, and served to licensees from the
engine registry of the
[engine product boundary plan](nucleus-engine-product-boundary-plan.md).

Gate: installing the published artifacts on a clean machine creates, runs, and
exports the template project.

## Phase 10 — Move Cutaway and Homo Infinitus onto projects

The Cutaway sample becomes an engine project in the engine repository's
`samples/`, built by `nucleus`. Homo Infinitus becomes an engine project in
its own repository, built with the published tool.

Gate: Cutaway's tests pass and it runs when built as a project, and Homo
Infinitus builds, runs, and exports with the published tool and engine release.
