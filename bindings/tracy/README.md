# swift-tracy

Swift bindings for the [Tracy](https://github.com/wolfpld/tracy) frame profiler. A thin C++ shim
compiles the Tracy client and exposes an ergonomic Swift `Trace` API over C++ interop. Tracy is
pinned as a source submodule, so nothing depends on a system installation.

```swift
import Tracy

Trace.setThreadName("render")
Trace.zone("frame") {
    // … work …
    Trace.plot("fps", 60.0)
}
```

## Off by default

The whole Tracy client is **inert unless `TRACY_ENABLE` is defined** — both C++ TUs compile to
nothing and the Swift API is a set of safe no-ops, so release builds pay nothing. Turn it on for a
build:

```sh
collider run --tracy --seconds 20
```

Collider enables the Tracy frameworks consistently for the complete
runtime build, launch, capture, and export workflow.

## System trace markers

On Linux and Android, `NUCLEUS_TRACE_MARKERS=1` makes every build write the
same zones, plots, messages, and frame ranges as atrace markers to tracefs's
`trace_marker`, where a system trace (Perfetto's `traced_probes`, or
`trace-cmd`) records them beside the kernel's own events. Without the
variable each call returns after one atomic load. `collider run --trace` and
`collider test LANE --trace` set it and record the trace.

## Layout

- **`Sources/TracyBridge`** — the C++ shim: `TraceBridge.cpp` (the `swift_tracy::TraceBridge`
  façade over the Tracy C API) + `TracyClientShim.cpp` (`#include "TracyClient.cpp"` from the pinned
  tree). The client is co-located with the bridge because SwiftBuild drops a standalone C++ archive
  from the cxx-interop link — the `___tracy_*` symbols must share the archive the Swift side links.
- **`Sources/Tracy`** — the Swift `Trace` API (zones, plots, messages, thread names).
- **`../../swift-tracy/third-party/tracy`** — the upstream Tracy submodule, pinned to the commit expected by the
  `tracy-capture` receiver.
