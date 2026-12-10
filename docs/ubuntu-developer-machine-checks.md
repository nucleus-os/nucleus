# Ubuntu developer machine checks

Status: open. Each check below needs an Ubuntu x86_64 developer machine,
26.04 or newer; hosted CI cannot run it, or cannot run it with the access it
needs. A finished check records its result in the plan or document it serves,
and leaves this list.

Set the machine up once with `tools/collider setup --install`, with the
declared Swift release first on PATH. A machine whose packages differ from
`collider/roles.json` builds what it cannot fetch under its own keys; its
results stand, and a measurement records the machine's Ubuntu release beside
it.

## 1. Shared module cache gate

The [Nucleus frameworks plan](nucleus-frameworks-plan.md)'s Phase 5 gate
needs the Linux measurement: after an edit, a framework recompiles faster
with its toolchain's shared module cache than with an empty one. The cache
is `~/.cache/nucleus/collider/module-cache/swift-<compiler>`, or under
`$XDG_CACHE_HOME` when that is set.

For each of `NucleusTypes`
(`foundation/Sources/NucleusTypes/Color.swift`) and `NucleusRenderer`
(`core/swift/Sources/NucleusRenderer/presentation/ComposeHelpers.swift`):

1. Build `framework.<Module>.release.linux-x86_64` once, so its
   dependencies are local and the cache is warm.
2. Append a distinct comment line to the source file, build again, and note
   the `framework.<Module>.release.linux-x86_64.compile passed in` time. Do
   this twice; the second is the warm time.
3. Remove the `swift-*` directory under the module cache, append another
   distinct comment, build, and note the time: the empty-cache time.
4. Restore the source file with `git checkout`.

Record both times for both modules beside the macOS measurements in the
plan's Phase 5 gate. Each edit must differ from every earlier one, or the
framework's product is reused and nothing compiles.

## 2. Editor through `collider lsp`

The frameworks plan's Phase 4 gate on Linux: open the checkout in an editor
or Claude Code using `collider lsp`, then confirm hover, go-to-definition
across frameworks, and diagnostics after an edit in a Linux-only framework
such as `NucleusWindowClientHost`. Once SourceKit-LSP finishes its first
background index, confirm find-references returns results across frameworks.

## 3. Wayland binding edit scope

The frameworks plan's Phase 2 gate: an edit to a Wayland protocol's
generated binding recompiles only the Wayland framework and the frameworks
whose interface it changes. Add a comment inside a function body in one of
the generated binding sources under `swift-wayland`, build
`framework.NucleusWindowClientHost.release.linux-x86_64`, and confirm the
plan output shows only that Wayland framework executing. Then make an edit
that changes a public declaration and confirm its importers execute too.
Restore the sources with `git checkout`.

## 4. GPU and seat checks

These need hardware hosted runners lack:

- `collider test gpu-drm.linux-x86_64` on a machine with a GPU render
  node, which also covers the Linux host's presentation test: the window
  client presents only through the GPU the compositor names as its dma-buf
  main device.
- `collider run` from a seat, which starts the development session; then
  `collider run --profile`, which records a Tracy capture and summarizes it.
