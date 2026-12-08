# Nucleus terminal plan

Status: active. Phase 3 follows Phase 2 of the
[NucleusUI desktop foundations plan](nucleus-ui-desktop-foundations-plan.md),
whose frame-time report its gate reads.

## Invariant

Nucleus has one terminal component, built from Ghostty's terminal emulation
library, libghostty-vt, and drawn by the Nucleus text stack. libghostty-vt owns
VT parsing, screen and scrollback state, Unicode cell widths, and key encoding;
Nucleus owns the pseudo-terminal, threading, rendering, input, and the view.
The Ghostty application, its renderer, its font stack, and its platform
frontends are not used, and Nucleus carries no fork of them. The component is
three root-package targets, `NucleusTerminalCore`, `NucleusPTY`, and
`TerminalView`, published in the SDK as the `NucleusTerminal` product with
libghostty-vt's archives as a binary target, so any Nucleus application
consumes it, the proprietary engine editor included. Its first consumer is
the game engine's debug console, and it lands with game engine development.
In the engine editor, terminals are items of the workspace windows of the
[Nucleus code editor](nucleus-code-editor-plan.md). If the deferred
[Collider UI](collider-ui-plan.md) resumes, its
terminal pane is a second consumer.

The terminal grid is the sole authority on where text is drawn. libghostty-vt
places every grapheme in a cell, and a wide grapheme in the cells it assigns,
and the Nucleus shaper's advances never move the cursor or the text out of the
grid. Programming ligatures draw within the grid: a ligature covering several
cells draws from the origin of its first cell across exactly those cells, and
every other glyph draws at the origin of its own cell.

## Phase 1 — Acquire and build libghostty-vt

libghostty-vt is pinned at release `vt-1.0.2` through its two release
tarballs: the source tarball and the dependency tarball published beside it at
`release.files.ghostty.org`. The dependency tarball holds every Zig package the
library needs, unpacked in Zig's package-cache layout, so the build passes it
with `--system` and never fetches. A host acquisition action downloads both,
checks each against a pinned SHA-256 and its minisign signature under the key
Ghostty publishes in `PACKAGING-LIBGHOSTTY.md`, and unpacks them into a pinned
local input. Zig is a pinned Collider host tool at 0.17.0, the release's
`minimum_zig_version`, acquired by a host action for macOS arm64 and Linux
x86_64 and mounted read-only where it runs.

A Collider task per target builds the static library and headers with
`-Doptimize=ReleaseFast -Dsimd=true -Dcpu=baseline` into the native SDK. The
SIMD fast path is required: its simdutf and Highway code parses terminal output
much faster than the scalar path, and Highway and simdutf choose the widest
instruction set the running CPU supports, so the baseline CPU target costs the
fast path nothing. The macOS arm64
build runs on the host. The Linux build runs in the Linux role's bubblewrap
sandbox with `-Dtarget=x86_64-linux-gnu.2.43`, matching the
Nucleus glibc floor. Every build uses a new, empty `ZIG_GLOBAL_CACHE_DIR`,
because a Zig 0.17 cache holding a package archive can crash the build. The
fast path uses the bundled simdutf and Highway, never `-fsys=simdutf` or
`-fsys=highway`: the bundled copies depend on no C++ standard library, so the
archive links into each platform's C++ closure unchanged. Nucleus
links the static library, so no SONAME is installed or packaged.

Gate: both targets build from a cold store with sandbox networking disabled, and a rebuild with unchanged inputs reuses every task. Each archive
contains the simdutf and Highway code paths, and a parse benchmark over a
recorded output stream runs at the SIMD build's throughput on every target. Each archive
references no C++ standard library symbol, the Linux archives bind no glibc
symbol newer than 2.43, and the root package links each archive with no
duplicate or unresolved symbol.

## Phase 2 — Wrap the core and implement the session

`NucleusTerminalCore` is a SwiftPM C target over `<ghostty/vt.h>` with a Swift
API for feeding bytes, resizing, reading the cell grid and its dirty rows,
reading scrollback, and encoding keys and mouse events. C types stay behind
that API; consumers see Swift values. The header parses under the root
package's C++ interoperability mode.

`NucleusPTY` implements the pseudo-terminal in Swift: `openpty`, a child in a
new session with the terminal as its controlling terminal, window size through
`TIOCSWINSZ`, and signals to the foreground process group.

`TerminalSession` owns one terminal and one PTY. A read source on the PTY
delivers output to the session's serial executor, which alone touches the
libghostty-vt terminal: it feeds the parser and publishes an immutable snapshot
of the changed rows, the cursor, and the modes the view needs. Input encoded on
the main actor is written to the PTY from the same executor. Scrollback is
bounded at 10,000 lines per session.

The session supports 256-colour and truecolour SGR, bracketed paste, SGR mouse
reporting, focus reporting, synchronized output, OSC 8 hyperlinks, the window
title, the bell, and the kitty keyboard protocol through libghostty-vt's key
encoding. OSC 52 never reads the clipboard; a clipboard write is delivered to
the session's owner, which decides whether to perform it, and no owner performs
it by default. The kitty graphics protocol and sixel are not supported.

Gate: recorded VT conformance streams replayed through `NucleusTerminalCore`
produce their expected grids on every target; a shell started through
`TerminalSession` reports the size set after each resize and exits on hangup;
an OSC 52 write reaches the owner and never the clipboard unaided.

## Phase 3 — Build the terminal view

`TerminalView` is a NucleusUI view over a `TerminalSession`. It draws each
snapshot's changed rows with the Nucleus text stack: one monospaced font with
fallback, graphemes at their cell origins, wide and combining characters,
ligatures, colours and attributes, the cursor, and selection. It draws through
a positioned glyph-run command that `GraphicsContext` gains in this phase,
recording glyphs the text backend shaped at explicit origins, which the
[code editor](nucleus-code-editor-plan.md) also draws through. Only changed rows redraw.

The terminal font is a monospaced font of its own setting, apart from the
code editor's, with the OpenType features the user names: programming
ligatures (`calt` and `liga`), stylistic sets, and character variants.
`FontDescriptor` gains OpenType feature settings with this phase, and its
`tabularDigits` flag becomes the `tnum` feature. A row shapes in runs of
adjacent cells that share a font and its features. A run splits at the cursor,
so the cell under the cursor draws its own character rather than part of a
ligature, and never where only colour changes, so a ligature takes the colour
of its first cell. Shaped rows are cached by their cells and features, and a
row of printable ASCII with ligatures off takes a fast path that maps
characters to glyphs without shaping.
Keyboard and mouse input encode through `NucleusTerminalCore`, text input
composes through NucleusUI's input method support, paste is bracketed when the
program asks for it, and the view resizes its session with its bounds. The
view draws into any NucleusUI surface, including one composited over external
GPU content.

Gate: full-screen terminal programs such as `vim` and `less` render and respond
correctly on the macOS host and the Linux Wayland host, input method
composition commits text, and while a command streams output, with ligatures
on and off, the view's 99th percentile frame time stays within the window's
display refresh interval in the foundations plan's frame-time report. In a
ligature font, `=>`, `!=`, and `->` draw as ligatures spanning exactly their
cells, every other glyph sits at its cell's origin, and moving the cursor onto
a ligature's cell shows that cell's own character.
