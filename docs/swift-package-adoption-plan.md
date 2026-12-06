# Apple Swift package adoption

Status: complete

## Invariant

First-party Swift code uses the standard library for synchronization. It uses a
maintained Apple Swift package when that package directly owns a collection,
complete-span parsing, or asynchronous-composition invariant that Nucleus would
otherwise have to reproduce across parallel state or manual bounds and
cancellation handling.

Externally structured binary input that is available as one complete span uses
`swift-binary-parsing` unless an external schema already owns its encoding. A
protobuf payload uses generated `SwiftProtobuf` types from its authoritative
`.proto` schema. Keyed state whose correctness depends on a parallel ordering
array uses an ordered collection. A FIFO whose admission path removes from the
front uses a deque when its size is not inherently tiny. A merged asynchronous
sequence has an explicit terminal event and cancellation path.

Purpose-built state machines remain purpose-built. Incremental parsers that must
distinguish incomplete input from malformed input, bounded tiny arrays,
same-build hot-path payload readers, structured task races, and clear loops do
not acquire package abstractions that weaken their contracts or merely shorten
their spelling.

`swift-collections`, `swift-algorithms`, `swift-async-algorithms`,
`swift-atomics`, and `swift-protobuf` are already resolved and checked out by
the repository's package graphs. Declaring a direct dependency on any of them
changes no pinned version, adds no fetch, and adds no checkout. The only new
package is `swift-binary-parsing`. Its macro target also brings SwiftSyntax into
the resolved graph. The root package and the `swift-java` fork therefore declare
the upstream SwiftSyntax URL at the exact revision already pinned by the
`third-party/swift-syntax` gitlink,
`050f1a346fbbac0ca2cfb15a95274f7bd1cf0ccf`. One URL and one revision own the
SwiftPM identity across direct and transitive edges; mixing a local path with
BinaryParsing's upstream URL is forbidden because SwiftPM warns today and will
reject that conflict in a future release.

Container execution never resolves. Every dependency this plan declares is
materialized by host-side SwiftPM resolution into the mounted scratch and cache
before Linux compilation, under the standing acquisition rule.

## Phase 1: A parsing library replaces the hand-written complete-span readers

Status: complete

`swift-binary-parsing` is a declared dependency of the root package at
exact version `0.0.2`, revision
`2655f40f579c686d44687ac4fed54c73c3c4be2e`. The package is pre-1.0 and permits
source-breaking minor releases, so the manifest uses an exact requirement. The
`BinaryParsing` product attaches to `NucleusCompositorPolicy`,
`NucleusCompositorWaylandRuntime`, and `NucleusCompositorRendererLinux`. Root
and SwiftJava SwiftPM dependencies use
the upstream SwiftSyntax URL at the gitlink's exact Swift 6.4 snapshot revision,
eliminating the duplicate local-path/remote-URL package identity.

Three independent readers now share the package's bounds and overflow discipline:

- `XCursor.Reader` is deleted. Xcursor file headers, TOC records, image headers,
  and pixels consume a `ParserSpan`; fixed-stride extraction bounds table and
  pixel byte counts before iteration or copying.
- `parseInFormatsBlob(_:)` bounds both fixed-stride tables before walking them,
  so count multiplication and offsets cannot overflow ahead of validation.
- The Xwayland property parsers bound client-controlled `value_len` against the
  xcb reply's actual response length before creating a `ParserSpan`. Integer and
  atom decoding no longer performs direct unaligned loads.

`PamHelperWire.ResponseParser` is not converted. It parses incrementally across
arbitrary pipe fragmentation and must distinguish incomplete from malformed on
every append, which is a state machine over a growing buffer rather than a parse
of a complete span.

`PaintPayload` is not converted. `readUInt32(_:_:)` and `readFloat(_:_:)` decode
a blob whose producer and consumer ship from the same build, on a per-frame path,
where a throwing bounds-checked parser is the wrong trade.

Gate evidence: `collider test compositor` passes. Xcursor, DRM, and Xwayland
coverage rejects oversized fixed-stride tables, truncated records, and xcb
declared-length/response-length mismatches. Root and Collider resolution files
record BinaryParsing version `0.0.2` at the declared revision and SwiftSyntax at
the declared snapshot revision. Resolution and Collider test output contain no
conflicting-identity warning.

## Phase 2: Ordered collections replace parallel order state

Status: complete

`swift-collections` is a declared dependency of the root package at `from:
"1.6.0"`, the version its transitive edges already resolved. The
`OrderedCollections` product attaches to `NucleusCompositorWaylandRuntime` and
`NucleusThemeAssetIO`; `DequeModule` attaches only to `NucleusThemeAssetIO`.

Three sites no longer keep a dictionary and a parallel ordering array
consistent by hand. Each is one `OrderedDictionary` whose explicit element
order is the eviction order:

- `SeatSerialLedger` holds one `records` dictionary. Both `invalidate`
  overloads are one `removeAll(where:)`, and the capacity trim is
  `removeFirst()`. Re-recording an existing serial refreshes its provenance and
  keeps its position, so a client cannot extend a serial's lifetime by
  replaying it.
- `BoundedThemeAssetIO` holds one `completed` dictionary. Key assignment does
  not make an existing entry most-recently used, so `touch(_:)` moves that
  element to the eviction tail with `move(keys:to:)` against `endIndex`.
- `XdgActivationManager` holds one `grants` dictionary, and `consumeToken(_:)`
  is one `removeValue(forKey:)`.

Key removal remains O(count), so this is not a complexity-class change; it
removes the possibility of keyed state and eviction order disagreeing.

`BoundedThemeAssetIO.pending` is a `Deque`, which makes `removeFirst()` in
`resolve(_:)` and `finish(_:value:)` O(1) on the admission path.

The bounded FIFOs stay `Array`. `IconThemeResolver.themeChain()` caps at sixteen
entries and `PerOutputRenderRects.put(_:_:)` caps at the tracked-output limit;
`Array` is the correct structure at those sizes and neither is converted.

Gate evidence: `collider test compositor` and `collider test core` pass.
`SeatSerialLedgerTests` covers kind, client, and surface scoping, consumption,
session and focus invalidation, and oldest-first capacity eviction, and
`XdgActivationTokenTests` covers one-shot grants and active-collision retry.
`BoundedThemeAssetIOTests` adds cache-hit coverage proving that a hit on the
oldest of two entries makes it newest, so admitting a third entry evicts the
other. `Package.resolved` records swift-collections `1.6.0` unchanged, adding no
fetch and no checkout.

## Phase 3: Standard-library synchronization replaces residual manual locks

Status: complete

`swift-atomics` is not adopted, and this phase closed the gap that its evaluation
exposed instead.

The Swift side was already on the standard library: `Synchronization` is imported
across the first-party graph, with `Atomic` and `Mutex` carrying concurrent
state. Every remaining atomic is `std::atomic` in C++ (`Graphite.cpp`,
`DeviceEventEmitter.cpp`, `TextRegistry.cpp`,
`NucleusPlatformTimerRegistry.cpp`), where Swift neither owns nor should own
the storage. The one capability `swift-atomics` has that the standard library
lacks — `UnsafeAtomic` constructed over an existing mmap'd address — has no
first-party use.

No Nucleus-owned Swift source declares a manual lock. Ten declarations moved to
`Mutex` over the state each one actually guards:

- `SwiftPackageGraphResolver` holds one `Mutex` over its memory map. The
  materialization body moved to a private overload taking that map `inout`, so
  the whole describe-cache-retain sequence still runs under one acquisition.
- `AppleContainerDrainRace` holds one `Mutex<Bool>`, and `AppleContainerPipe`
  holds one `Mutex` over a `State` value carrying its two termination flags.
  Both resume continuations, cancel the read source, and finish the stream
  outside the lock, so a cancel handler cannot re-enter it.
- Six Collider test-support captures — in `CommandConsoleTests`,
  `RunProgressReporterTests`, `RepositoryCacheTests`, and
  `RunTerminalSummaryTests` — hold their recorded output directly in a `Mutex`.
- `VulkanLaneTestSupport` replaces its hand-initialized `pthread_mutex_t`, and
  the `init`/`deinit` pair that owned its lifetime, with a `Mutex<Void>` that
  serializes the Vulkan lifetimes themselves.

Nine `@unchecked Sendable` annotations became unnecessary and are removed, along
with the `@safe` annotation the Vulkan gate needed for its unsafe pointer work.
`AppleContainerPipe` keeps `@unchecked Sendable`: its `readSource` is a mutable
`any DispatchSourceRead`, which the lock never guarded and which the conversion
does not address.

Gate evidence: `collider test all` passes. No Nucleus-owned Swift source outside
vendored third-party and `swift-sdk/source` trees declares `NSLock`,
`pthread_mutex_t`, or `os_unfair_lock`.

## Phase 4: One terminating sequence replaces the Collider progress side task

Status: complete

`swift-async-algorithms` is a declared dependency of `collider` at
`from: "1.1.5"`, the version its transitive edges already resolved, and the
`AsyncAlgorithms` product attaches to `ColliderCLI`.

`consumeRunObservations(_:console:registry:run:repaintInterval:)` no longer
spawns a side `Task` that sleeps in a loop, and no longer tears one down through
`defer`. A shared `RunProgressEvent` enum carries `.observation`, `.pulse`, and
`.finished`. `chain(observations.map(RunProgressEvent.observation),
[RunProgressEvent.finished].async)` appends one terminal event to the finite
observation branch. That branch is merged with an `AsyncTimerSequence` mapped to
`.pulse`, and one serial `for await` handles every event. The loop breaks on
`.finished`, which retires the merged iterator and cancels the infinite timer
branch; `RunProgressReporter.finish()` runs once after the loop, reached by both
the terminal event and caller cancellation. The design guarantees one consumer
and explicit termination; it preserves the merged sequence's arrival order and
claims no deterministic ordering for events that become ready simultaneously.
The repaint interval is a defaulted parameter so cadence is provable without
real-time waits at the production interval.

`RunProgressReporter` keeps its hand-written throttle. `minimumAppendInterval`
and `lastEmissionDate` in `canEmit(at:)` express what `_throttle` expresses, but
that operator is still underscored in 1.1.5 and is not adopted.

`ProcessRunner.run` is not converted. Its `withThrowingTaskGroup` races a command,
a body, and a cancellation signal to a single winner; that is a task race, not a
stream combination, and `TaskGroup` is already the right structure.

Gate evidence: `collider test collider` passes. `ColliderCLITests` covers
observation delivery and exactly one final render on natural stream completion,
repaint cadence while the stream stays open, caller cancellation as the only
exit when the stream never finishes, and a render count that stops growing once
the terminal event retires the timer branch. `Package.resolved` records
swift-async-algorithms `1.1.5` unchanged, adding no fetch and no checkout.

## Rejected surfaces

`swift-atomics` is rejected for the reasons in Phase 3. The standard library
covers first-party Swift, and the remaining atomics belong to C and C++ at
boundaries Swift does not own.

`swift-algorithms` is rejected. The candidate sites are a handful of
`var seen = Set<...>` accumulation loops in `RenderCoreOutputs`,
`GraphicsContract`, and the Vulkan generator that `uniqued()` would shorten, and
one `stride(from:to:by:)` batch loop in `CoreColliderRecipe` that
`chunks(ofCount:)` would express. These are cosmetic and do not justify a
declared dependency.
