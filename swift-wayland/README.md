# swift-wayland

**Wayland protocol bindings**, built as Collider frameworks and generated from the vendored protocol XML by
`SwiftWaylandGen` and `wayland-scanner`. Runtime modules import the binding module for their role;
they do not run protocol generation themselves.

Generated dispatch isolation, handler binding, and resource ownership are
defined by [Swift Wayland Architecture](../docs/desktop/wayland/swift-wayland-architecture.md).

Unlike [`swift-vulkan`](../swift-vulkan) (a fixed API generated
once and shipped), Wayland is a *menu* of protocols consumed in one of two modes. This package
ships **both modes pre-built over the full vendored protocol set**, so protocol selection is a
runtime decision (which globals a consumer advertises / binds), not a compile-time one.

## Modules

| product | for | contents |
|---|---|---|
| **`WaylandServerC`** | compositors | server-side event senders + request-handler vtables, façading `<wayland-server.h>` |
| **`WaylandClientC`** | clients | client-side proxy inlines, façading `<wayland-client.h>` |
| **`WaylandProtocolsC`** | both | the `wl_interface` marshalling (mode-independent) — linked alongside either mode module |

A compositor depends on `WaylandServerC` + `WaylandProtocolsC` and `import WaylandServerC`; a
client depends on `WaylandClientC` + `WaylandProtocolsC` and `import WaylandClientC`. The modules
are systemLibraries façading libwayland's own headers, so a consumer needs libwayland at
build/link time but nothing else.

## Protocol set

The full vendored set (62 protocols): core `wayland.xml`, upstream `wayland-protocols` @ v1.50
(stable + staging + unstable), and curated kde/wlr extras (`wlr-layer-shell`, `kde-blur`,
`kde-kwin-appmenu`, …). Deprecated/duplicate versions whose stable successors are present
(`tablet-unstable-v2`, `xdg-shell-unstable-v5`, `linux-dmabuf-unstable-v1`, the duplicate
`presentation-time`) are excluded to avoid duplicate `wl_interface` symbols.

The generated modules are committed. Regenerate after a protocol bump:

```sh
collider generate wayland
```

It writes the generator's tree into the checkout, removing files it no longer
generates, and `wayland.generated-check` then accepts it. The generator runs on
the Linux role; a Mac fetches the tree CI built for the same inputs.

`SwiftWaylandGen` is its own package, [`generator`](generator): building it resolves only
swift-syntax, never Nucleus's modules or system libraries. Its tests run there too.

## Consumers

- A Wayland compositor imports `WaylandServerC`.
- A Wayland client imports `WaylandClientC`.
