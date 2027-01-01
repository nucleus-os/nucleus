# swift-wayland

**Wayland protocol bindings**, built as Collider frameworks and generated from the vendored protocol XML by
`SwiftWaylandGen` and `wayland-scanner`. Runtime modules import the binding module for their role;
they do not run protocol generation themselves.

Generated dispatch isolation, handler binding, and resource ownership are
defined by [Swift Wayland Architecture](../../docs/desktop/wayland/swift-wayland-architecture.md).

## Modules

| product | for | contents |
|---|---|---|
| **`WaylandWire`** | servers | Framing, checked arguments and event encoding |
| **`WaylandServer`** | compositors | Socket scheduling, objects, registries, resource lifetime and SHM |
| **`WaylandServerDispatch`** | compositors | Generated Swift request dispatch and typed event senders |
| **`WaylandClientC`** and **`WaylandProtocolsC`** | clients | Native proxy inlines and protocol descriptors |
| **`WaylandClient`** and **`WaylandClientDispatch`** | clients | Typed proxies and generated event listeners |

Collider builds the client scanner from a checksum-pinned Wayland release.
Only the independent wire test oracle links libwayland-server.

## Protocol set

The vendored set (69 protocols): core `wayland.xml`, upstream `wayland-protocols` @ v1.50
(stable + staging + unstable), and curated kde/wlr extras (`wlr-layer-shell`, `kde-blur`,
`kde-kwin-appmenu`, …). Deprecated/duplicate versions whose stable successors are present
(`tablet-unstable-v2`, `xdg-shell-unstable-v5`, `linux-dmabuf-unstable-v1`) are excluded to avoid duplicate `wl_interface` symbols.

Only server dispatch includes KDE blur and app-menu. The
[protocol inventory](../../third-party/inventory.json) selects the permissive
subset for client bindings and shared opcodes.

The generated modules are committed. Regenerate after a protocol bump:

```sh
collider generate wayland
```

It writes the generator's tree into the checkout, removing files it no longer
generates, and `wayland.generated-check` then accepts it. It runs on Linux and on
a Mac, and both write the same files.

`SwiftWaylandGen` is its own package, [`generator`](generator). Collider stages it beside the
swift-syntax revision its task pins, so building it reads no network, none of Bitmeadow's modules
and no system libraries. Its tests run there too.

## Consumers

- A compositor imports `WaylandServer` and `WaylandServerDispatch`.
- A client imports `WaylandClient` and `WaylandClientDispatch`.
