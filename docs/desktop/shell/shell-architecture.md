# Bitmeadow Shell Architecture

## Invariant

`bitmeadow-shell` is an out-of-process native Swift Wayland shell. Product code
imports public `BitmeadowUI`; the runtime owns Wayland roles, platform services,
input translation, scene publication, Vulkan presentation, and lifecycle. The
shell contains no JavaScript execution path. The [NitroUI evaluation](nitroui-shell-plan.md)
proposes React orchestration over these same native BitmeadowUI views,
including specialized components authored directly in Swift.

## Ownership graph

```text
ShellProduct
  Swift views + typed state + typed user actions
                  │
                  ▼
             BitmeadowUI
                  │
                  ▼
ShellRuntime.NativeSurfaceRegistry
  WindowScene + surface geometry + input association
                  │
                  ▼
WindowClientRender
  Skia Graphite + client-owned DMA-BUF buffers
                  │
                  ▼
             Wayland compositor
```

The shell and ordinary Linux applications each create a
`BitmeadowDesktopHost` and a render wake sink. The shell supplies its
private Wayland descriptor and awaits [registry discovery](../../architecture/bitmeadow-runtime-architecture.md#presentation-clocks)
inside its main loop. `ShellHost` continues with the same reactor.
The [session contract](../session/bitmeadow-session-contract.md#shell-selection-and-recovery)
defines how it receives that descriptor and reports readiness.

`ShellServices` resolves icon names, themes and pixel sizes to
paths. The scene adapter translates UI image queries. The power monitor
owns the system bus connection and watches UPower ownership and property
changes. On disconnect it clears the reading, ignores callbacks from the
retired connection and schedules a bounded retry through the host
reactor. An absent device on a live connection requires no retry timer.

`ShellProductController` retains product state across output hotplug and creates
one `ShellBarProduct` view tree per output. `ForeignToplevelManager` and Linux
services project protocol-specific state into product-owned Swift values.
Product actions return as typed commands; no serialization bridge sits inside
the process.

`NativeSurfaceRegistry` is the single lifecycle owner behind layer-shell and
session-lock roles. It associates a Wayland surface with a BitmeadowUI `Window`,
registers input, maintains logical/pixel geometry and scale, owns the render
presenter identifier, and removes all of them in reverse order.

`WindowScenePublicationContext` supplies the authoritative semantic and visual
contexts. The reactor publishes that scene on explicit state or animation
demand, then `BitmeadowWindowClientRenderEngine` renders each configured surface's buffer presenter. Clock,
input-repeat, tooltip, service, authentication, and presentation deadlines are
folded into the reactor wait plan; idle operation does not redraw periodically.

The lock screen uses the same native scene and surface registry as the bar. PAM
runs in `BitmeadowShellPamHelper`, keeping arbitrary PAM modules outside the
Wayland/Vulkan shell process.

The shell publishes at the earliest due target. The [application render owner](../../../platforms/linux/window-client/Sources/WindowClientRender/RenderOwner.swift)
selects and draws each output on its own clock. Startup readiness consumes
commit replies and image residency from that owner. The shell awaits GPU
teardown before leaving its main loop.

Each presenter selects its own window root from the shared scene. Overlap
between wallpaper, bar and lock geometry cannot select a sibling's content.
When an image becomes GPU-resident, each consuming output repaints before
acknowledging that resource generation. See the [compositor protocol boundary](../compositor/shell-agnostic-compositor-architecture.md)
for client-visible roles and authority.

## Bar layout and activation

Each output bar lays out start, center, and end sections along its main axis.
The center section uses the midpoint of the whole bar. A separate underlay
draws hover and capsule chrome behind adjacent eligible widgets, outside hit
testing and widget layout. A widget reports activation with its anchor in bar
coordinates. The shell decides which panel to present. Widgets refresh when
their data changes and use `UIContext` animation demand for animated content.
Bar settings come from the configuration service's typed shell projection.

[BarView](../../../desktop/shell/Sources/ShellProduct/BarView.swift)
uses a custom container to give each section its own anchor in the bar.
The two ends follow inline direction on a horizontal bar. On a vertical
bar they stay at the top and bottom. Each section fits its widgets and
fills the thickness of the bar. Underlay geometry follows frame delivery.

## Shortcut alignment

Pass the keys and action separately to the
[shortcut list](../../../desktop/shell/Sources/ShellProduct/ShellFeedbackView.swift).
The list resolves a shared edge for the action labels from the widest
key combination. Reserve at least half the usable width for actions.
Each row wraps independently and exposes the shortcut and action as a
single accessible item. Resize and text scaling recompute the guide in
that list alone. Scroll the document when rows exceed the overlay.
