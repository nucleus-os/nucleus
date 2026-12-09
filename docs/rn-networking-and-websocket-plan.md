# React Native networking, WebSocket, and Blob plan

Status: superseded by the [NitroUI platform plan](nitro-ui-platform-plan.md).
Its Swift transports move to that plan's Phase 6, and its Phase 10 deletes
React Native's networking modules and this document.

## Invariant

Nucleus uses React Native's portable C++ `NetworkingModule` and
`WebSocketModule` from `ReactCxxPlatform` and owns only the platform client
factories, loader integration, Blob contract, and qualification of its Linux
x86_64 and Android products. The durable delivery, transport-ownership, and
bounds rules live in
[the runtime architecture](nucleus-runtime-architecture.md#react-native-networking).

## Phase 1 — Admit the upstream portable modules

Status: complete.

Compile the selected RN `react/http`, `react/io`, and runtime-provider sources
in the RN native SDK. Register `NetworkingModule` and `WebSocketModule` through
the existing Nucleus TurboModule provider and `RuntimeJSCallInvoker`.

Gate: Nucleus registry and lifecycle tests instantiate, invoke, and destroy
both upstream modules without a platform network implementation.

Achieved state: the existing ReactCxxPlatform native target compiles RN 0.87's
`react/http` and `react/io` sources, including the portable `NetworkingModule`
and `WebSocketModule`; the minimal Folly archive includes the `IOBuf`
implementation those sources require. The React runtime registers both
upstream TurboModules through its existing registry and runtime-owned
`CallInvoker`. Private unavailable client factories make pre-backend requests
fail through RN's normal completion and socket event contracts instead of
adding parallel request or event semantics.

Gate evidence: the Fabric runtime contract test resolves both modules, invokes
HTTP cancellation and WebSocket lifecycle methods, observes their asynchronous
RN device events, and destroys the host cleanly under `collider test runtime`.

## Phase 2 — Supply production HTTP and WebSocket clients

Status: complete.

Implement `IHttpClient` with AsyncHTTPClient and `IWebSocketClient` with
NIOWebSocket. Both clients share SwiftNIO's singleton event-loop group. Swift
owns connections, TLS, redirects, cookies, streaming, cancellation, bounded
buffers, and shutdown. Thin C++ adapters translate React Native's existing
interfaces into one typed per-runtime C++ transport façade. Self-contained
request values cross by value, `std::function` captures own Swift transport and
callback lifetimes, and request/socket tokens own cancellation and teardown.
No NIO or AsyncHTTPClient type, opaque context pointer, C vtable, or manual
retain/release callback crosses that boundary.

Support TLS verification, redirects, headers, text and base64 request bodies,
streaming responses with backpressure, request cancellation, WebSocket text
frames, ping/pong, close handshakes, and deterministic teardown. Phase 3 adds
multipart, Blob, and WebSocket binary payloads because RN's portable client
interfaces do not carry those types to a platform backend.

Keep one runtime-owned cookie jar above AsyncHTTPClient, which parses cookies
but intentionally does not store them. Apply domain, path, secure, expiration,
and deletion rules before dispatch and after every response, including redirect
responses.

Gate: local HTTP/HTTPS and WebSocket fixtures cover success, malformed peers,
redirects, cancellation, backpressure, disconnect, runtime shutdown, and
reconnect behavior.

Achieved state: the runtime-owned AsyncHTTPClient and NIOWebSocket transports
share SwiftNIO's singleton event-loop group behind one typed C++ façade. They
enforce TLS verification, bounded redirect and response handling, cookie rules,
streaming demand, cancellation, text and base64 request bodies, WebSocket text
and control frames, and deterministic runtime teardown.

Gate evidence: `collider test runtime` passes local HTTP, HTTPS, and WebSocket
fixtures covering headers, text and base64 bodies, redirect cookies,
incremental response delivery, explicit cancellation, deadline timeouts,
truncated HTTP bodies, rejected and malformed WebSocket peers, remote
disconnect, close/reconnect behavior, and shutdown with requests and sockets in
flight.

## Phase 3 — Complete Blob integration

Status: complete.

Inventory the JS Blob/File/FormData contract not supplied by the portable C++
modules. Implement only the missing store, slice, URI, request-body, response,
and socket-binary integration through first-party TurboModule code. Bound blob
memory and temporary storage and cancel all transfers when either the blob or
runtime retires.

Gate: RN compatibility tests cover text, binary, multipart, upload/download
progress, blob slicing, blob-backed requests, blob responses, and WebSocket
binary delivery.

Achieved state: one runtime-scoped, memory-bounded Blob store now supplies the
missing RN `BlobModule` and `FileReaderModule` contracts. Composite Networking
and WebSocket TurboModules continue to delegate ordinary operations to RN's
portable modules and intercept only Blob descriptors, Blob response types,
multipart Blob URLs, and binary socket frames. Blob data is capped at 64 MiB
per runtime, multipart assembly at 64 MiB, and WebSocket messages at 16 MiB.
The typed Swift/C++ transport carries owned byte vectors and supports bounded
fragmented-binary reassembly without exposing NIO state or borrowed storage.

Gate evidence: `collider test runtime` passes a local integration fixture that
creates, slices, reads, and releases Blob data; checks data URLs; sends raw and
multipart Blob-backed HTTP bodies with upload progress; materializes a Blob
HTTP response with download progress; and round-trips both Blob-mode and
base64-mode WebSocket binary messages, including a fragmented binary response.
The runtime-shutdown gate also passes with HTTP and WebSocket work in flight.

## Phase 4 — Qualify Linux x86_64 and Android

Status: active.

Run one contract suite on Linux x86_64 and Android arm64, both built in the
Linux x86_64 role. Measure
large-transfer memory, callback latency, idle wakeups, cancellation latency, and
teardown cleanliness.

Gate: all targets expose the same RN behavior, link their platform's C++
standard library, validate TLS through
their declared trust store, and leave no worker, socket, request, callback, or
temporary blob resource after runtime shutdown.
