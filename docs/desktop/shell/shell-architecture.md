# Nucleus Shell Architecture

## Invariant

`nucleus-shell` is an out-of-process native Swift Wayland shell. Product code
imports public `NucleusUI`; the runtime owns Wayland roles, platform services,
input translation, scene publication, Vulkan presentation, and lifecycle. The
shell contains no JavaScript execution path. The [NitroUI evaluation](nitroui-shell-plan.md)
proposes React orchestration over these same native NucleusUI views,
including specialized components authored directly in Swift.

## Ownership graph

```text
NucleusShellProduct
  Swift views + typed state + typed user actions
                  │
                  ▼
             NucleusUI
                  │
                  ▼
NucleusShellRuntime.NativeSurfaceRegistry
  WindowScene + surface geometry + input association
                  │
                  ▼
NucleusShellRender
  Skia Graphite + client-owned DMA-BUF buffers
                  │
                  ▼
             Wayland compositor
```

`ShellProductController` retains product state across output hotplug and creates
one `ShellBarProduct` view tree per output. `ForeignToplevelManager` and Linux
services project protocol-specific state into product-owned Swift values.
Product actions return as typed commands; no serialization bridge sits inside
the process.

`NativeSurfaceRegistry` is the single lifecycle owner behind layer-shell and
session-lock roles. It associates a Wayland surface with a NucleusUI `Window`,
registers input, maintains logical/pixel geometry and scale, owns the render
presenter identifier, and removes all of them in reverse order.

`WindowScenePublicationContext` supplies the authoritative semantic and visual
contexts. The reactor publishes that scene on explicit state or animation
demand, then `ShellRenderEngine` renders each configured surface's buffer presenter. Clock,
input-repeat, tooltip, service, authentication, and presentation deadlines are
folded into the reactor wait plan; idle operation does not redraw periodically.

The lock screen uses the same native scene and surface registry as the bar. PAM
runs in `NucleusShellPamHelper`, keeping arbitrary PAM modules outside the
Wayland/Vulkan shell process.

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
