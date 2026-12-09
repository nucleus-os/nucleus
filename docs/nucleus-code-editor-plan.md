# Nucleus code editor plan

Status: active. Phase 1 follows Phase 3 of the
[engine product boundary plan](nucleus-engine-product-boundary-plan.md), which
creates the engine repository the editor is built in. Phases 1 and 2, the
buffer and syntax, need no UI. Phase 3
follows Phase 7 of the [macOS Metal app host plan](macos-metal-app-host-plan.md)
and Phase 2 of the [Linux application host plan](linux-app-host-plan.md), which
bring text input to both hosts; the
[NucleusUI desktop foundations plan](nucleus-ui-desktop-foundations-plan.md),
whose commands, windows, views, and frame-time report it uses; and Phase 3 of
the [Nucleus terminal plan](nucleus-terminal-plan.md), whose glyph-run command
it draws through. Phase 5 follows Phases 5 through 9 of the
[NitroUI platform plan](nitro-ui-platform-plan.md), which bring NitroUI's
desktop pointer, keys, focus, menus, windows, and accessibility, and hosts
terminals once the terminal plan is complete.
Phases 1 through 6 depend on no engine phase. Phase 7 follows Phase 1 of the
[engine projects and editor plan](nucleus-engine-projects-and-editor-plan.md),
Phase 8 its Phases 2 and 4, and Phase 9 its Phase 4, Phase 3 of the
[engine scripting plan](nucleus-engine-scripting-plan.md), and Phase 7 of the
[NitroUI platform plan](nitro-ui-platform-plan.md).
Phase 3 of the projects and editor plan builds on Phase 5 here.

## Invariant

The engine editor edits a project's code with one code editor component. Its
text model, layout, and drawing are Nucleus's own; tree-sitter supplies syntax;
each language's own language server supplies everything semantic; each
runtime's own debug adapter supplies debugging. Nucleus implements no
completion, navigation, refactoring, type checking, linting, or debugger of its
own. A capability a language's server or adapter lacks is absent from the
editor or fixed upstream, never reimplemented beside it.

The editor serves the languages an engine project is written in. First Swift,
C++, and C, in a project's `native/` package, and TypeScript, TSX, and
JavaScript, in its NitroUI application and Nitro specs. Then
Slang for shaders, JSON for `package.json` and `tsconfig.json`, and Markdown.

**A NitroUI application over native text.** The editor application is a
NitroUI application on NucleusUI. Its windows, panes, tabs, file tree,
finder, palette, settings, and the engine editor's panels are React
components. The code editor surface, the terminal, and the engine viewport
are NucleusUI views that NitroUI hosts as native views, because their input
must never wait on JavaScript: a keystroke, an input-method composition, a
terminal's input, and the viewport's input are handled on the native side,
and the frame budget below holds while the JavaScript thread is busy. The
editor is developed with NitroUI's dev server and Fast Refresh, and ships as
Hermes bytecode, as exported games do.

The component is part of the engine's closed tier under the
[engine product boundary plan](nucleus-engine-product-boundary-plan.md):
targets of the engine repository's root package, compiled with the engine's
Swift settings and `package`-visible within it. It reaches the platform only
through the public API of the published SDK. The engine editor application
consumes it, `NucleusEngine` does not re-export it, the engine release carries
none of it, and no exported game links it:

- `CodeBuffer`: the rope, buffers, anchors, transactions, multibuffers, and line
  diff, with no UI dependency;
- `CodeSyntax`: tree-sitter, syntax maps, and language definitions with their
  queries;
- `CodeEditorView`: the NucleusUI view, its display map, layout, drawing, and
  input, which NitroUI hosts as the `CodeEditor` native view;
- `LanguageClient`: the Language Server Protocol client;
- `DebugAdapterClient`: the Debug Adapter Protocol client;
- `EditorWorkspace`: workspaces, with their worktree, buffer store, search,
  version control, and server and debug-session registries, exposed to the
  editor's React application as Nitro modules; the windows, panes, and tabs
  that hold code editors, terminals, and the engine editor's panels are that
  application's components.

**Instances.** A workspace is one open project or addon directory. It owns one
buffer per file, shared by every view of that file in every window, and one
process per language server, shared by every window. A view owns only its
selections, scroll position, and folds. The editor application is one process
per login session holding any number of windows over any number of
workspaces. A window holds any number of code editors and terminals in panes
and tabs, and two views of one file edit the same buffer.

**Responsiveness.** The main actor does work proportional only to what changed
and what is visible. Work proportional to a file's or a project's size
(loading, saving, parsing, wrapping, searching, diffing, and server traffic)
runs on a background executor over an immutable buffer snapshot, and its
result is mapped forward through the edits made since. The edit a key event
makes appears in the first frame presented after it. The frame budget in
every gate below is the one Phase 3 of the NucleusUI desktop foundations plan
defines: the 99th percentile frame time of the window's frame-time report stays
within the display refresh interval of its screen. Structural gates count
through NucleusUI's publication metrics and the counters each module exposes.

**Process boundary.** Language servers, debug adapters, and formatters are
child processes the workspace owns, started from the toolchain the project's
build provisions and never found on `PATH`; `git` is the system's.
A crash in any of them, or in project code one loads, such as an ESLint
configuration or a Swift macro, leaves the editor running. The editor itself
still never builds, cooks, or runs project code.

## Decisions

- **Zed's architecture, not Zed's code.** The buffer is a rope over a
  summarized B-tree. The view maps buffer coordinates to the screen through
  layered incremental transforms. Syntax is a map of incrementally reparsed
  tree-sitter layers. Search results, references, diagnostics, and changes are
  multibuffers of excerpts edited in place. Zed proved this design at the
  performance this plan targets. Zed's editor is GPL-licensed Rust on its own
  UI framework, so Nucleus takes none of its code or tree-sitter queries.
- **A code buffer beside `TextView`.** NucleusUI's `TextField` and `TextView`
  remain the controls for form and prose text: a `String` model and
  paragraph layout through SkParagraph fit bounded rich text. Source files
  need a rope, line layout cached per display line, and a display map, so the
  code editor's types serve only source.
- **No web editor.** Monaco or VS Code inside CEF would put a second text
  stack and Chromium's memory and input latency into the engine editor,
  sharing no drawing or input-method path with `TerminalView`.
- **React composes; native views type.** The editor's shell is React because
  it is layout and state, which Fast Refresh changes in place, and because it
  makes the editor NitroUI's largest desktop application, exercising the
  platform's pointer, keys, focus, menus, windows, lists, and accessibility
  under real load. Text, terminals, and the viewport stay native, where input
  latency and frame time are decided.
- **Each language's own server.** sourcekit-lsp, clangd, TypeScript's native
  server, ESLint's server, slangd, and VS Code's JSON server are each built
  for their language. Phase 7 maps them.
- **clangd answers C++ through sourcekit-lsp.** A project's C++ lives in
  targets of its Swift package, and SwiftPM owns those targets' compiler
  arguments. sourcekit-lsp reads them from SwiftPM, starts clangd for C and
  C++ files with them, and forwards their requests, and its index spans both
  languages, so a Swift call into C++ navigates to the C++ definition. A clangd request sourcekit-lsp does not forward is fixed in
  sourcekit-lsp upstream.
- **TypeScript 7's native server.** TypeScript 7 replaced `tsserver` with a
  native language server that speaks LSP directly. The editor runs the server
  of the project's pinned `typescript` package, with no adapter between.
- **Debuggers are each runtime's own adapter.** lldb-dap debugs Swift and C++,
  and VS Code's `js-debug` debugs JavaScript running in Hermes, which speaks the
  Chrome DevTools Protocol.
- **Typed protocol messages from swiftlang.** `LanguageClient` builds on
  `swiftlang/swift-tools-protocols`, the LSP types and JSON-RPC transport
  sourcekit-lsp itself uses. DAP has no Swift package, so
  `DebugAdapterClient` declares the `Codable` messages it uses.
- **Third-party native code compiles in the engine repository.** tree-sitter,
  its grammars, and PCRE2 are C submodules of the engine repository, compiled
  as SwiftPM targets as the rest of its third-party code is.
- **Version control through the `git` command.** Git's own porcelain and
  batch interfaces serve status, blobs, and blame, with no library binding.

## Phase 1 — Build the buffer

`CodeBuffer`'s rope is a persistent B-tree of UTF-8 chunks of at most 128
bytes that never split a scalar or a CRLF pair. Each node stores the summary
of its subtree: bytes, UTF-16 units, newlines, and the lengths of its first,
last, and longest lines. Converting between byte offsets, UTF-16 offsets, and
rows and columns, and slicing, take O(log n). A snapshot is an immutable,
`Sendable` value that shares nodes with its buffer and is taken in O(1).

A `Buffer` is a main-actor object holding the current snapshot, a version that
increases with every edit, and each edit's patch. An edit is a batch of
replacements applied at once, so a multi-cursor edit is one version. A
transaction groups edits with the selections before and after them. Undo and
redo apply inverse edits and restore those selections. Consecutive typing
coalesces into one transaction until the caret moves or typing pauses.
Input-method composition is provisional and enters history only when
committed.

Positions that must survive edits are anchors: an offset with a bias.
Selections, diagnostics, folds, breakpoints, and search matches all hold
anchors, in sorted anchor sets that each edit transforms in one pass. A result
computed on a background executor carries the version of the snapshot it read.
The buffer maps the result forward through the patches since that version,
which it retains while a request still references them.

A `MultiBuffer` presents an ordered list of excerpts, each a range of a
buffer, as one text. An edit in an excerpt edits its buffer, so every view of
that buffer changes. Every editor view displays a multibuffer; a file is a
multibuffer of one excerpt spanning its buffer.

A file loads off the main actor into a rope built bottom-up. Text is UTF-8, a
byte-order mark is kept, and the file's line ending is recorded and written
back. A file that is not valid UTF-8 opens read-only and shows why. Saving
writes a temporary file beside the target and renames it into place, keeping
permissions and writing through symbolic links. A save over a file changed on
disk since it was read stops and reports the conflict. A line diff, histogram
diff over lines refined by characters within changed lines, turns a file
changed on disk into the minimal edits to its buffer, so a reload keeps every
anchor outside the changed lines.

Gate: property tests drive random edits, undo, and redo against a `String`
model, and the two agree on text, conversions, and anchor positions. An edit
allocates only the nodes on its path, counted by the rope's node-allocation
counter. A 100 MiB, two-million-line file loads into a rope of at most 150
MiB. Reloading a file an external process changed moves no anchor outside the
changed lines.

## Phase 2 — Parse syntax

The editor compiles tree-sitter and the grammars for Swift, C, C++, TypeScript
and TSX, JavaScript, JSON, Markdown and its inline grammar, and Slang, each a
submodule pinned at a revision that includes its generated parser, so no build
runs the grammar generator. `CodeSyntax` wraps the library in a Swift API over
parsers, trees, queries, and cursors. A parser reads the rope through
tree-sitter's chunked input callback, never a contiguous copy.

A language is a definition: its grammar; the file names and extensions it
claims (`.h` claims C++, because a project's headers are interop headers); its
highlight, injection, indent, bracket, fold, and outline queries; its comment
tokens; its bracket and quote pairs; and its word characters. The queries are
Nucleus's own files beside the definitions, begun from each grammar
repository's MIT-licensed queries.

Each buffer has a syntax map: the root tree and one layer per injection, such
as a Markdown code fence. An edit applies `ts_tree_edit` to every layer at
once, so highlights shift with the text, then reparses incrementally. The
reparse runs on the main actor within a one-millisecond budget, which covers
typical edits to typical files, and otherwise on a background executor from a
snapshot, mapped forward on arrival.

From the syntax map, `CodeSyntax` answers what the view and its editing
commands ask: highlight runs by capture name over a range, so a view asks only
for what it shows; the indentation a new or pasted line takes; matching
brackets; the syntax node enclosing a range, for expanding and shrinking a
selection; fold ranges; and the outline.

Gate: highlight captures for a fixture in each language match recorded
goldens, including a Markdown fence highlighted in its fenced language;
indentation fixtures in each language produce their expected text; edits to a
two-million-line Swift file never hold the main actor past the reparse budget;
after random edits, every highlight query on the incrementally reparsed map
matches a parse of the same text from scratch.

## Phase 3 — Build the editor view

`CodeEditorView` is a NucleusUI view over a multibuffer and its own
selections.

The display map converts multibuffer coordinates to display rows and columns
through layers, each updated incrementally from the patch of the layer below
it: inlays, which Phase 7's inlay hints fill; folds; tab expansion; soft wrap;
and blocks, which hold excerpt headers and inline panels such as a
diagnostic's full message. Soft wrap is computed on a background executor, and
rows it has not reached display unwrapped until it does.

The code font is a setting of its own, apart from the terminal's: any
installed font, monospaced or proportional, with fallback, and the OpenType
features the user names, which turn programming ligatures (`calt` and `liga`)
and stylistic sets and character variants (`ss01`, `cv01`) on and off,
through the OpenType feature settings `FontDescriptor` gains in Phase 3 of
the terminal plan. Lines are shaped through the text backend's HarfBuzz
shaper, the shaping the terminal view's glyph runs introduce, and cached by
their text, style runs, font, and features. Shaping
runs split only where the font or its features change, never where the
highlight colour does, so highlighting never breaks a ligature, and a ligature
takes the colour of its first character. A monospaced font with ligatures off
takes a fast path: printable ASCII maps characters to glyphs directly, without
shaping. A long line is shaped in fixed-length segments, so a multi-megabyte
line shapes only the segments in view.

Every position on screen comes from shaped advances, never from a fixed cell
width, so proportional fonts lay out exactly. A tab advances to the next tab
stop, a multiple of the tab size times the width of a space measured from the
start of the line, and indent guides sit on those stops. Line numbers use
tabular figures. A caret inside a ligature sits at the font's ligature caret
position from its `GDEF` table, or else at an equal division of the glyph's
advance among the characters it covers, so the caret and a selection stop
between the `=` and `>` of `=>`. Vertical caret movement and column selection
keep a goal position in points rather than a character column, so they follow
what is drawn. Soft wrap measures with the font's cached character advances
and never waits for shaping.

Text draws through the positioned glyph-run command that `GraphicsContext`
gains in Phase 3 of the terminal plan. The text area is a stack of band views
of a fixed row count, each with its own retained recording. Scrolling records
only bands that come into view, and an edit re-records only the bands whose
display rows changed. Selections, highlights, and the caret are separate
layers, so moving a selection or blinking the caret records no text. The
gutter draws line numbers and fold, diagnostic, breakpoint, and change markers
on the same bands.

The minimap beside the text area draws the editor's display rows at a small
fixed row height, each token a block in its highlight colour at its character
columns, never glyphs, so it neither shapes text nor depends on the font. Its
bands keep retained recordings as the text area's do: scrolling records only
bands that come into view, and an edit re-records only the bands of the rows
it changed. When the file is taller than the minimap, the minimap scrolls with
the editor in proportion. A slider shows the visible region and scrolls the
editor when dragged or clicked. The minimap marks selections and search
matches, and the same diagnostics, version-control changes, and breakpoints
the gutter marks. Accessibility treats it as decorative, because the scroll bar
already reports position. It is shown by default, and a setting hides it.

Syntax highlights draw by capture name through the theme, a light and a dark
one following the scene's appearance, and a breadcrumb bar shows the outline
path at the caret. Every editing operation is a command in the `CodeEditor`
context of the foundations plan's Phase 1, with default bindings that follow
each platform's conventions. Editing covers:

- multiple cursors, added above and below, at the next or every occurrence,
  and by modified click, and column selection;
- movement and deletion by grapheme, word, and line; indent and outdent;
  moving, duplicating, and joining lines;
- copying several selections, and pasting the same number distributed one to
  each;
- pointer selection by click, double-click for a word, triple-click for a
  line, drag, and shift-extend;
- input-method composition through NucleusUI's `TextInputClient`, with the
  marked range in the buffer;
- auto-indent on newline and paste, auto-closing and surrounding with bracket
  and quote pairs, bracket matching, expanding and shrinking the selection by
  syntax node, folding, and comment toggling, from Phase 2's syntax map.

The view exposes a text element to NucleusUI's `AccessibilityTree` with the
visible lines, the caret, and the selection, and answers range queries for the
rest of the buffer from its snapshot.

Gate: on the macOS host and the Linux Wayland host, a two-million-line Swift
file scrolls end to end and takes typing at its end within the frame budget
while it reparses, in a monospaced font, in a monospaced font with ligatures
on, and in a proportional font, with the minimap shown; a 10 MiB single-line
file scrolls horizontally within the frame budget. A keystroke shapes only its
edited display lines and records only the text and minimap bands that hold
them; scrolling by one band records one band; caret blinking records only the
caret layer. In a ligature font, the caret stops between the characters of
`=>`, `!=`, and `->`, and a ligature keeps its glyph across a highlight colour
change. Column selection in a proportional font covers the same horizontal
span on every line. The minimap's token blocks match their lines' highlights,
and dragging its slider scrolls the editor to the rows under it. The frame-time report shows every key event's
edit in the next presented frame. A multi-cursor edit undoes as one step, and
input-method composition commits text and leaves no history for its
provisional states.

## Phase 4 — Build the workspace

`EditorWorkspace` opens a project or addon directory. Its worktree indexes the
files under the root, honours `.gitignore`, skips the directories the
project's build writes, and stays current through FSEvents on macOS and
inotify on Linux. A file tree component lists it, and a fuzzy finder matches
paths by segment, both reading the worktree through its Nitro module.

The buffer store holds one buffer per canonical path. A file changed on disk
reloads into its buffer through Phase 1's line diff when the buffer has no
unsaved edits. Otherwise the editor shows the disk version as a diff beside
the buffer, to keep or discard. Modified buffers save when their window loses
focus and before the editor builds, plays, launches, or reloads anything, so
what runs is what is shown. `.editorconfig` sets each file's indentation, tab
width, final newline, and trailing-whitespace policy.

Search runs on PCRE2 with its JIT compiler, with literal, regular-expression,
case, and whole-word modes. The signed macOS application carries the hardened
runtime's JIT entitlement for it. Find in a buffer highlights matches in view
first and counts the rest in the background, and replace applies as one
transaction. Project search scans files in parallel off the main actor, reading
open buffers from their snapshots rather than from disk. It streams results
into a multibuffer with context lines, in which matches edit in place, and
replace-all edits each buffer as one transaction.

Gate: project search over a 100,000-file fixture tree returns exactly the
matches of a reference scan while the frame budget holds; results for an open
buffer reflect its unsaved text; ignored files appear in neither the tree, the
finder, nor search; a file an external process edits reloads with every
anchor outside the changed lines in place, and the same edit to a modified
buffer shows the disk version for resolution.

## Phase 5 — Build workspace windows

The editor application, the engine repository's NitroUI application
`tools/editor`, is a single-instance application under Phase 3 of the
foundations plan: one process per login session holds every window, and
launching it with a project opens or raises that project's window in the
running process. Each workspace window is a NitroUI window whose value names a
window and its workspace, so a command opens another window over the same
workspace.

A workspace window's content is a React tree of split views whose leaves are
tabbed panes, over NucleusUI's `SplitView` and `TabView`. A tab holds an
item: a code editor, the `CodeEditor` native view; a terminal, the
`TerminalView` native view over a `TerminalSession` of its own started in the
workspace root; or, from Phase 3 of the projects and editor plan, an engine
panel such as the viewport, a native view, or the inspector, a React
component. An item is the tab's model: a code editor
item holds its multibuffer and its selections, scroll position, and folds as
anchors, and a terminal item holds its session, so a tab moved to another
window builds its view there and keeps its state. A window holds any number of
each. Splitting an editor opens a second view of the same buffer with its own
selections. Closing a window leaves the workspace's buffers, servers, and
terminals to its other windows. Closing a workspace's last window stops its
servers and hangs up its terminals. Each workspace's layout, its windows'
sizes, and their split positions are saved in the project's state directory
and restored when the workspace reopens.

Every navigation goes into a per-pane history that back and forward walk: go
to file, go to line, recent files, and following a definition. A path with a
line and column in terminal output, or an OSC 8 link to a file, opens in an
editor at that position.

Every editor, terminal, and workspace operation is a command in the
`CodeEditor`, `Terminal`, `FileTree`, or `Pane` context, with default bindings
that follow each platform's conventions, and the user keymap file overrides
them. The palette is a fuzzy-filtered list of the commands the current focus
can perform, with their bindings. Context menus in the workspace hold only
command items, so anything reachable by a right-click is also in the palette
and takes a binding. User settings (font, theme, soft wrap, format on save)
are one JSON file, applied live.

Gate: in two windows over one project, each holding code editors and
terminals, an edit in one window appears in the other window's view of that
file in the same frame; with the JavaScript thread held busy, typing in a code
editor and a terminal still meets the frame budget; a code editor tab dragged between windows keeps its
selections, scroll position, and folds, and a dragged terminal keeps its
process; closing one window leaves the other's servers and terminals running;
a reopened project restores its layout; a compiler error path printed in a
terminal opens its file at its line; launching the editor with an open project
raises that project's window in the running process.

## Phase 6 — Show version control

Status comes from `git status --porcelain=v2 -z`, refreshed when the
repository's files change, and blobs from one long-lived `git cat-file --batch`
per repository.

- The gutter marks lines added, changed, and removed against `HEAD`, diffed by
  Phase 1's line diff on a background executor as the buffer changes. A hunk
  reverts to `HEAD` as one transaction.
- Blame annotates the current line, and the whole gutter on request, from
  `git blame --porcelain` over the buffer's current text.
- The changes view is a multibuffer of every uncommitted hunk in the
  workspace, edited and reverted in place. It is where a person reviews the
  code an agent changed from a terminal. The file tree colours files by status.

Staging, committing, branches, and history stay in the terminal.

Gate: on a fixture repository, gutter hunks and blame match `git diff` and
`git blame`; an external process's edit appears in the gutter and the changes
view after its file event; reverting a hunk restores `HEAD`'s lines exactly.

## Phase 7 — Connect language servers

`LanguageClient` speaks LSP to server processes that the workspace starts
through swift-subprocess when it first opens a file in their language: one
actor per server, JSON-RPC over standard input and output, and standard error
into the server's log. Document changes go out as incremental changes built
from buffer patches, coalesced per frame and versioned by buffer version.
Position encoding is negotiated, and conversion in either encoding runs
through the rope's summaries. A server that exits restarts with backoff and
reopens its documents, and its diagnostics clear until it republishes them.

Each server executable comes from the toolchain the project's build
provisioned:

| Language | Server | From |
|---|---|---|
| Swift | sourcekit-lsp, with background indexing | the pinned Swift toolchain |
| C, C++ | clangd, through sourcekit-lsp | the pinned Swift toolchain |
| TypeScript, TSX, JavaScript | TypeScript 7's native language server | the project's pinned `typescript` |
| TypeScript, TSX, JavaScript | ESLint's language server from `vscode-eslint`, under Bun | the project's pinned `eslint` and the engine's configuration |
| Slang | slangd | the Slang release of engine core Phase 6 |
| JSON | VS Code's JSON language server, under Bun | the engine release |

sourcekit-lsp prepares targets in a scratch directory of its own in the
project's state directory, never in the store the project's build writes,
because its background preparation is a writer the build does not schedule. ESLint's
server carries React's hooks and compiler lints. The JSON server validates
`package.json` and `tsconfig.json` against the schemas the engine release
carries, and fetches nothing.

Formatting goes through the same servers: swift-format through sourcekit-lsp
and clang-format through clangd. Prettier formats TypeScript, TSX, JSON, and
Markdown; it has no language server, so the editor runs the project's pinned
Prettier under Bun as a formatter over standard input and output. Format on
save is a per-language setting.

Through the servers, the editor provides:

- completion with snippets, documentation resolved on selection, import edits,
  and commit characters, filtered on the client at each keystroke;
- signature help, hover, and highlights of a symbol's other occurrences;
- diagnostics, pushed and pulled, shown inline, in the gutter, and in a
  diagnostics multibuffer for the workspace;
- definition, declaration, type definition, implementation, and references,
  with several results opening a multibuffer;
- rename, code actions, and quick fixes, each applied as one transaction per
  buffer and listed in a multibuffer of its edits;
- inlay hints in the display map's inlay layer, and semantic tokens over the
  syntax highlights;
- document and workspace symbols, call and type hierarchies, and folding and
  selection ranges;
- linked editing of JSX tag pairs, and import updates through
  `workspace/willRenameFiles` when a file is renamed in the tree;
- Swift macro expansion into read-only buffers.

Markdown in hovers and completion documentation is parsed with the tree-sitter
Markdown grammar and drawn as styled text, with code blocks highlighted in
their language. Each server's indexing progress shows in the window's status
bar, its log opens as a read-only buffer, and a command restarts it.

Gate: in the template project, each pinned server provides completion, hover,
definition, references, rename, a code action, diagnostics, and formatting in
Swift, C++, TypeScript, TSX, and Slang sources; ESLint reports a missing effect
dependency in a component and applies its suggested fix; a Swift call into the
native package's C++ navigates to the C++ definition; killing each server
restarts it and its diagnostics return; the frame budget holds while
sourcekit-lsp indexes and while a 10,000-item completion list filters on each
keystroke.

## Phase 8 — Build, test, and reload from the editor

Building, running, and testing a project report diagnostics as records with
a file, range, severity, message, related locations, and fixes. The records
come from the Swift and C++ compilers, NitroUI's bundler, the shader compiler,
and the asset cook. The editor shows them with the language servers'
diagnostics, labelled by source, and replaces them on the next build. A fix
applies like a code action. Each build's output opens as a read-only buffer
whose paths link to their files.

Saving a source file reaches running builds through Fast Refresh, and saving
a shader triggers the reload Phase 4 of the projects and editor plan provides.

Swift tests come from sourcekit-lsp's test discovery, and TypeScript and
capture tests from the project's test listing. Each test gets a gutter marker
that runs it, and its outcome shows at its declaration and each failure at its
failing line.

Gate: a Swift compile error, a C++ compile error, a bundling error, and a
shader compile error from a build each appear at their source range
with their message; a Swift test and a TypeScript test run from their gutter
markers and report their outcomes at their declarations; a failing assertion
shows at its line; saving a component reaches the launched game through Fast
Refresh with its state kept.

## Phase 9 — Debug native and script code

`DebugAdapterClient` speaks DAP to adapter processes, one session per
debugged runtime. Several sessions run at once, so the viewport's runtime and
a launched game can both be stopped.

- **Swift and C++** debug through lldb-dap from the pinned toolchain, attached
  to a runtime the editor started. Development builds of the runtime carry the
  get-task-allow entitlement on macOS, and on Linux name the editor as their
  tracer through `PR_SET_PTRACER`, so attaching needs no elevated rights under
  Yama. Both land in the runtime's development builds with this phase.
- **TypeScript** debugs through `js-debug`, VS Code's JavaScript debug
  adapter, under Bun. It attaches over the Chrome DevTools Protocol to the
  runtime's Hermes runtimes through the inspector of Phase 7 of the NitroUI
  platform plan: the main runtime and each Worklets runtime, including each
  engine's render-thread runtime, which the
  [engine developer tools plan](nucleus-engine-devtools-plan.md) also reads. Breakpoints map to TypeScript sources through the bundle's
  source maps. A paused render-thread runtime stops its engine's frame loop,
  and its views keep presenting their last frame.

The editor provides breakpoints with conditions, hit counts, and log messages;
exception breakpoints; threads and call stacks; variables expanded on demand;
watches; stepping and running to a line; and a debug console item evaluating in
the selected frame. Breakpoints are anchors, persisted per project in its
state directory, so they survive edits and restarts.

Gate: breakpoints in a project module's Swift frame listener and in a C++
function stop the viewport runtime and show locals; a breakpoint in a frame
listener worklet stops the render thread at its TypeScript line with its
captured values inspectable; a breakpoint in a NitroUI press handler stops
the main runtime while the game's windows keep presenting; the viewport
runtime and a launched game are debugged at once; the editor
holds its frame budget while a runtime is paused; killing a paused runtime
ends its session and leaves the editor running.

## Deliberate omissions

- AI completion, edit prediction, and hosting agents in the editor. Agents
  work in terminal panes, and their code changes are reviewed in Phase 6's
  changes view.
- Languages beyond those above, and refactorings, analyses, or lint rules that
  no server provides.
- An extension API for the code editor.
- Collaboration, remote development, and notebooks.
- Vim and Emacs emulation.
- Staging, commit, branch, and history interfaces.
- Restoring unsaved buffers across restarts; buffers save when their window
  loses focus.
- Windows, which follows the deferred
  [Windows Vulkan app host plan](windows-vulkan-app-host-plan.md).
