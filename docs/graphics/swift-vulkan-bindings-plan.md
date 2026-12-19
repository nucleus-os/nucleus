# Swift Vulkan bindings

Status: active. Phases 1 and 2 are complete in [binding qualification](../architecture/system-architecture-qualification.md#graphics-independence).
Phase 3 is in progress. Complete Phases 3 and 4 after [render concurrency](render-concurrency-and-presentation-pipeline-plan.md)
Phase 2 and before its device owner moves in Phase 3. Open render Phase 4
with Phase 5. Complete Phase 6 immediately before the
[native compositor experiment](native-render-execution-plan.md#phase-3--isolate-the-native-compositor-opportunity).

## Invariant

Swift expresses a Vulkan command with the same arguments, lifetime and
cost as a direct call through the C function pointer. Make invalid
combinations hard to construct. Keep obligations that require knowledge
of other commands explicit at the call site.

| Owner | Responsibility |
| --- | --- |
| `VulkanC` | Vendored C layout, calling conventions, platform declarations and loader ABI |
| `VulkanGen` | Interpret the matching registry and generate Swift declarations and checked call boundaries |
| `Vulkan` | Typed identities, scoped borrows, dispatch, result values and structural ownership |
| Platform integration | Native surface lifetime, presentation and image exchange requirements, platform evidence for queue selection |
| Vulkan renderer backend | Rendering requirements, capability negotiation, device creation, imports, barriers, physical resources and command encoding |
| Render device owner | Queue access, submission order, completion and retirement across Graphite and native work |
| [GPU platform](nucleus-gpu-plan.md) | General device capabilities and shader tools for independent consumers |

Keep the binding API at `package` visibility or narrower and independent
of graphics policy, hosts, Skia and the public GPU abstraction. Generate
from the registry once for all targets. Keep raw calls at a documented
unsafe boundary until their contracts are modeled. Migrate all consumers
of a replaced API together. Use current source locations until their
owning moves and update the links with each move.

## Phase 1 — Reconcile feature selection and enablement

The [renderer contract](../../backends/vulkan/Sources/RendererVulkan/NucleusVulkanRequirements.swift)
leaves synchronization2 disabled. The
[feature query](../../backends/vulkan/Sources/RendererVulkan/NucleusVulkanResources.swift)
rejects missing requested bits only. Enable synchronization2 with its
first consumer in Phase 5.

Use explicit requirements from the selected
[integration](../architecture/nucleus-runtime-architecture.md#platform-and-backend-independence).
Supply instance requirements before instance creation and surface or
queue evidence before device selection. Keep the selection algorithm
independent of OS switches. Android supplies its surface and requests
swapchain support. Linux requests external memory and synchronization
for its actual uses. Keep modifier discovery with the Linux integration.
Headless rendering requests neither presentation nor image exchange.

Use one renderer declaration per capability for the API version, extension
or promotion route, queue requirements, feature bits and commands. Derive
the query, selection predicate, exact enable set and missing-capability
diagnostic from it. Distinguish supported, requested and enabled. Check
loader and device versions separately. Audit the requirements Graphite
receives against the device actually created. Preserve the Vulkan 1.4
floor and existing presentation contracts.

**Gate.** For headless, Linux external images and Android swapchains,
vary support and requirement independently. Prove an unused feature
cannot veto selection, a missing requirement prevents creation and an
enabled bit was both requested and supported. Use recording probes to
reject DMA-BUF queries on Android and swapchain requirements on Linux.
Exercise selection without either capability on the headless path.
Compare actual create inputs and device selection with the existing
host fixtures after any change to presentation requirements.

**Evidence.** Linux renderer and compositor tests passed after selection
and creation adopted the same contract. The synthetic matrix reproduced
the unused synchronization feature failure before the change and passed
for all three modes afterward.

## Phase 2 — Make registry interpretation verifiable

Preserve the [generator and ABI controls](swift-vulkan-qualification.md#registry-and-abi)
and measure output changes. Use the
[registry model](../../bindings/vulkan/Tools/VulkanGen/Model.swift) to retain
command signatures, result sets, handle parents, structure members,
pointer levels, constness, lengths, optionality and fixed arrays. Preserve
structure tags, chain roots, duplicate rules, external synchronization,
platform protection, API filters, dependencies, promotions and aliases.
Keep the C importer authoritative for memory layout and function types.

Drive symbol inclusion from the target's declared platform guards,
independent of the host running the generator. Resolve aliases to shared
semantics while preserving each legal loader name and its availability.
Parse integer values at their declared width.
Replace silent zero substitution, discarded name collisions and skipped
unresolved commands with diagnostics naming the declaration and cause.
Distinguish intentionally excluded APIs from malformed selected input.
Record which declarations have raw access only and why.

**Gate.** Reproduce existing supported behavior or account for each
correction against the pinned headers. Run independent registry fixtures,
ABI probes and the [Collider regeneration checks](swift-vulkan-qualification.md#generation-and-build-cost).
Keep the generator, headers, registry, generated sources, tests and
Collider declarations together.

**Evidence.** The macOS generator fixtures and Linux C probes passed
before relocation. After relocation the generated file matched byte for
byte and Android compiled the typed surface call. The [qualification record](swift-vulkan-qualification.md#registry-and-abi)
distinguishes Android cross-compilation from device execution.

## Phase 3 — Resolve dispatch and borrow structures

Generated command lists now select base, instance and device functions
once per owner. Resolution records the first missing command and continues
to find cleanup functions. The renderer supplies the resolved properties
query to Linux device matching. Android surface creation uses the guarded
generated command. The host owns native window acquisition. Both Vulkan
adapters now borrow typed device feature chains. The shared enumeration
helper checks written counts and preserves the failing command and result.

Finish handing validated groups of nonoptional functions to each
operation. Keep optional groups explicit. A resolved address alone cannot
establish feature enablement. Preserve enough bootstrap dispatch to
unwind every partial creation.

Initialize imported structures with the correct `sType`. Generate scoped
input and writable output chains with checked roots, legal members and
stable aligned storage. Check exclusions the registry cannot express in
the adapter. Give temporary views nonescapable lifetimes. Use borrowed
`Span` inputs and scoped writable storage where their representation
matches the ABI. Validate count units, shared lengths and narrowing.
Copy returned values out without dangling chain or array pointers.
Treat retained callbacks and user data as explicit owned lifetimes.

Next migrate DMA-BUF import and export, then presentation chains.
Preserve raw result codes including unknown values.
Interpret timeout, incomplete enumeration and suboptimal presentation at
their operation boundaries. Preserve the failing command in diagnostics.

**Gate.** Pass the [dispatch and borrowing matrix](swift-vulkan-qualification.md#dispatch-and-borrowing)
and repeat Phase 1 through real generated calls. Exercise the same
feature set before and after migration on every affected target.

## Phase 4 — Separate handle ownership from in-flight use

Complete on the existing executor before render Phase 3. Bind each handle
kind to its imported representation. Prevent accidental interchange even
where C imports several kinds as the same pointer type. Distinguish borrowed
queue and swapchain images, pool children and independently destroyed
objects. Extend the existing noncopyable owners and retained parent
lifetimes. Generate creation and destruction pairs only when ownership,
partial success, allocator and parent rules are unambiguous.

Keep a submitted use alive independently of the lexical handle borrow.
The renderer records device generation and completion evidence. The
binding cannot infer safety to recycle from a Swift reference count.
Track imported descriptor ownership on both success and failure. Reject
cross-device handle use when binding resources to an encoder. Keep external synchronization
with the queue or pool owner. Sharing immutable dispatch data grants no
permission to submit concurrently.

**Gate.** Pass [ownership and retirement](swift-vulkan-qualification.md#ownership-and-retirement)
before moving executors. Repeat under the new owner in render Phase 3.
Keep device-wide idle waits confined to explicit shutdown or recovery.

## Phase 5 — Prove command encoding on a real copy

Open render Phase 4 after the display and cursor handoffs. Generate
direct typed command calls for command buffers, image barriers, copy,
semaphore waits and signals and queue submission. Derive the stage and
access vocabulary at full width. The renderer decides which hazards to
resolve and which queue owns each subresource.

Borrow a recording command buffer for a bounded scope on its owner.
Encode directly through the validated function pointers. Keep arrays
and structures live through the call and referenced resources live
through execution. End or abandon recording explicitly. A binding call
never submits work implicitly or waits to reclaim scratch storage.

Require and enable synchronization2 with its first consumer. Migrate
[the cross-device copy](../../backends/vulkan/Sources/RendererVulkan/DmaBufImageCopy.swift)
to `vkCmdPipelineBarrier2` and `vkQueueSubmit2`. Preserve the Graphite
signal, foreign ownership transfers, layout transitions, sync file and
per-slot fence. Migrate related submissions only where their contracts
match. Remove replaced calls and requirements. Keep binary synchronization
at external boundaries that require it.

**Gate.** Compare the previous and new copy on identical inputs. Prove
ordering, output pixels and retirement with delayed semaphore and display
completion. Pass the [command cost comparison](swift-vulkan-qualification.md#command-cost)
and refresh the Graphite control before changing graph execution.

## Phase 6 — Supply the native drawing commands

After native execution Phase 2 and visual batching, supply the smallest
complete draw workload. Use a resident textured quad, a color attachment,
a sampled image, pipeline and descriptor bindings, viewport, scissor and
instanced draws. Validate and enable dynamic rendering on the device used
by that workload. Use the [renderer shader build](nucleus-gpu-plan.md#renderer-shader-build)
for this fixture. Shader reflection owns shader data layout. The Vulkan
generator owns Vulkan argument layout.

**Gate.** Compare typed and direct calls for the same draw stream before
comparing native execution with Graphite. Require matching output,
validation and command cost. Repeat the Graphite control with equivalent
device creation and separate setup cost from encoding. Give the experiment
the qualified encoder. Retain independent binding fixtures even if a
native draw loses the renderer comparison.

Record durable usage and regeneration rules in the binding README and
keep [qualification](swift-vulkan-qualification.md) with the bindings'
supported workloads. Update the later GPU consumer and platform plans,
remove execution references and retire this plan. Future consumers extend
the same binding with each new operation.
