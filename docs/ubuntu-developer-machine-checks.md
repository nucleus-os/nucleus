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

## 1. Window-client unowned-reference crash

Hosted CI's Linux test lanes and `sanitize.undefined` fail on it; it is
accepted until reproduced here.

**Symptom.** Two Linux integration test targets trap with
`Fatal error: Attempted to read an unowned reference but object 0x… was
already destroyed`:

- `NucleusWindowClientPasteboardIntegrationTests`, in
  `productionEndpointsRejectOversizedTransferAndRecover()`;
- `NucleusWindowClientInputIntegrationTests`, in
  `ordinaryWindowAndPopupRolesConfigureThroughPublicClientAPI()`, in the
  `sanitize.undefined.shell-wire-boundaries` lane.

Both run the compositor's Wayland runtime and a window client in one
process. The trap aborts the test process, so every later target in the lane
reports `blocked`. macOS is unaffected: the code is Linux-only.

**Mechanism.** When the last reference to a main-actor object drops off the
main actor, its `isolated deinit` does not run in place: it is queued as a
job on the main actor and runs later. Any `unowned` reference that deinit,
or a callback that can run before it, reads may by then name a freed object.
A standalone Swift program reproduces the exact message this way.

**Tried.** Each change made the named references `weak` and skips the work
once the owner is gone; none removed the trap, and each remains correct on
its own:

- the window client's seat and text-input listeners' owners;
- `WlDataSource.dataExchange`, `ZwlrLayerSurface.shell`, `SeatBinding.seat`,
  `ZxdgExported.foreign`, and `XdgPopup.shell` / `XdgToplevel.shell`
  (`4fc7e936`);
- `WindowList`'s window callbacks, and the virtual keyboard's and pointer's
  `host` (`c8afa045`).

**Missing evidence.** No backtrace reaches the log. Linux test lanes set
`SWIFT_BACKTRACE` and name the toolchain's `swift-backtrace-static`, yet the
trap prints only the fatal error. The likely cause, unconfirmed, is that
Ubuntu's Yama `ptrace_scope=1` stops the backtracer, a child of the crashed
process, from reading its parent.

**Steps.**

1. Run `collider test test.NucleusWindowClientPasteboardIntegrationTests.linux-x86_64 --filter productionEndpointsRejectOversizedTransferAndRecover`.
2. If no backtrace prints, retry with `sudo sysctl kernel.yama.ptrace_scope=0`;
   if that prints one, make the test lanes' backtraces independent of it.
3. Otherwise build the lane with `--debug`, run its test runner under
   `lldb`, and break on `swift_abortRetainUnowned` to name the reference and
   its owner.
4. Fix that reference, then search for the same pattern across the
   compositor runtime and window client rather than weakening references one
   at a time.

## 2. Shared module cache gate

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

## 3. Editor through `collider lsp`

The frameworks plan's Phase 4 gate on Linux: open the checkout in an editor
or Claude Code using `collider lsp`, then confirm hover, go-to-definition
across frameworks, and diagnostics after an edit in a Linux-only framework
such as `NucleusWindowClientHost`. Once SourceKit-LSP finishes its first
background index, confirm find-references returns results across frameworks.

## 4. Wayland binding edit scope

The frameworks plan's Phase 2 gate: an edit to a Wayland protocol's
generated binding recompiles only the Wayland framework and the frameworks
whose interface it changes. Add a comment inside a function body in one of
the generated binding sources under `swift-wayland`, build
`framework.NucleusWindowClientHost.release.linux-x86_64`, and confirm the
plan output shows only that Wayland framework executing. Then make an edit
that changes a public declaration and confirm its importers execute too.
Restore the sources with `git checkout`.

## 5. GPU and seat checks

These need hardware hosted runners lack:

- `collider test test.gpu-drm.linux-x86_64` on a machine with a GPU render
  node, which also covers the Linux host's presentation test: the window
  client presents only through the GPU the compositor names as its dma-buf
  main device.
- `collider run` from a seat, which starts the development session; then
  `collider run --profile`, which records a Tracy capture and summarizes it.
