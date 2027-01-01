# swift-tracy

Swift bindings for the [Tracy](https://github.com/wolfpld/tracy) frame profiler. A thin C++ shim
compiles the Tracy client and exposes an ergonomic Swift `Trace` API over C++ interop. Tracy is
pinned as a source submodule, so nothing depends on a system installation.

```swift
import Tracy

Trace.setThreadName("render")
Trace.zone("frame") {
    // … work …
    Trace.plot("fps", Int64(60))
}
```

## Off by default

The Tracy client requires `TRACY_ENABLE`. To record a native Tracy capture,
run

```sh
collider run --profile --seconds 20
```

Collider enables the Tracy frameworks consistently for the complete
runtime build, launch, capture, and export workflow.

## System trace markers

On Linux and Android, `BITMEADOW_TRACE_MARKERS=1` makes every build write the
same zones, plots, messages, and frame ranges as atrace markers to tracefs's
`trace_marker`, where a system trace (Perfetto's `traced_probes`, or
`trace-cmd`) records them beside the kernel's own events.
`collider run --trace` and `collider test LANE --trace` set it unless
`--trace-markers=false` is given. Record a native Tracy profile separately.
See the [recording contract](../../docs/graphics/render-benchmarking.md#recording-contract).

Use `Trace.report` for one observation whose integer fields belong
together. Collider converts each atomic marker into a Perfetto instant
on a process track. An optional flow joins two observations by process,
owner and operation. Keep names literal and omit unavailable values.
The observation time dates the report. Use `Trace.interval` only when
both clock readings are known. Native Tracy profiles keep their zones
and receive no system reports.

## Layout

- **`Sources/TracyBridge`** — the C++ shim: `TraceBridge.cpp` (the `swift_tracy::TraceBridge`
  façade over the Tracy C API) + `TracyClientShim.cpp` (`#include "TracyClient.cpp"` from the pinned
  tree). The client is co-located with the bridge because SwiftBuild drops a standalone C++ archive
  from the cxx-interop link — the `___tracy_*` symbols must share the archive the Swift side links.
- **`Sources/Tracy`** — the Swift `Trace` API (zones, plots, messages, thread names).
- **`../../third-party/tracy`** — the upstream Tracy submodule, pinned to the commit expected by the
  `tracy-capture` receiver.
