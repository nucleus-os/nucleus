# Module dependency enforcement in Collider

Status: active. Phase 1 is complete. Complete Phases 2–4 in
[system architecture Phase 2](nucleus-system-architecture-plan.md#phase-2--enforce-the-graph) before
[Collider performance](../collider/collider-build-performance-plan.md) Phase 5.

## Invariant

For each supported build, every active first-party source import has an
explicit direct edge. Each edge has a consumer and a purpose. Reaching a
module through another module never grants permission to import it.
A public re-export deliberately lets clients use the exporting module's
vocabulary. An explicit import of the defining module still needs an edge.

Keep Collider's single module catalog
authoritative for build tasks, SDK export, editor preparation and graph
reports. Compute closures for delivery and linking separately from direct
access. Keep the Go build independent of Nucleus runtime libraries.

## Phase 1 — Establish evidence

Complete. The [catalog report](system-architecture-qualification.md#reproduce-the-graph)
reproduced on both roles. Its paths agree with Collider's closures for
every root. The [compiler trials](system-architecture-qualification.md#real-compiler-edits)
measure all six independence rows and the shared Vulkan control. The
Android lifecycle suite has a declaration but no runnable lane. Separate
declared reach from proven direct use when applying the following rules.

Start from [Graph](../../collider/internal/framework/graph.go). Its declaration
order rules out cycles. Its source check accepts a Swift import reachable
transitively on any platform. For example, the application umbrella
re-exports Diagnostics through a graph that reaches it via Foundation.
The compositor server, window manager and window scene declare broad host
and UI dependencies. Inspect conditional code, generated inputs and native
linkage before classifying any edge as unnecessary.

Record stable module identity, source owner, domain, role, product exposure,
platforms, language, native access, test scope and shared library membership.
Record direct imports, public exports, native linkage, generated inputs,
build tools, resources and runtime loading as distinct reasons. One edge
may carry several reasons. Classify external system libraries separately.
Keep the graph declaration and its derived reports in one direction.

Classify the [platform and backend roles](nucleus-system-architecture-plan.md#platform-and-backend-independence)
independently of paths and build hosts. Record the capability a backend
implements, the native facilities a platform supplies, the dependencies
each integration joins and the product or runtime that selects them.
Identify mixed responsibilities inside a single module. A legal import
graph cannot establish that a Swift value carries portable semantics.

For each role and configuration record product and executable closures,
test-only reachability, interface dependencies, loaded libraries and paths
to foreign code. Include Android targets built on Linux. Preserve the
toolchain, target, flags, generation inputs and revision with the evidence.
Record incomplete coverage explicitly.

Use the shared [invalidation fixtures](../collider/collider-build-performance-plan.md#phase-2--establish-the-baseline-and-invalidation-fixtures).
Measure a clean build, a warm build, a body edit, a package interface edit
and a public API edit using isolated fixtures. Record compiler work,
relinks, retests, cache reuse and critical path. Also measure startup,
resident memory, loaded images and the existing desktop and GPU workloads
on matched hardware. Separate shipping builds from instrumented builds.

Gate on reproducible reports for both roles. Explain a path from each
shipped root to every dependency and identify every test or tool that
would otherwise ship. Use the existing Collider skill and task catalog
for verification. Introduce no second build manifest.

### Independence fixtures

Extend the [invalidation matrix](../collider/collider-build-qualification.md#invalidation-matrix)
with isolated implementation edits that leave consumer interfaces unchanged.
Use the [Phase 1 measurements](system-architecture-qualification.md#real-compiler-edits)
as bounds on excess work. In system Phase 2 enforce each row on a small
graph and reject wider invalidation on the real catalog. Require the
stated independence on the real products by
the indicated system phase. Keep the fixtures with their owners thereafter.

| Edit | Must rebuild and revalidate | Must remain reusable | System phase |
| --- | --- | --- | --- |
| Wayland client dispatch | Client dispatch and affected application and shell links and tests | Compositor policy and server builds | 2 |
| Linux evdev translation | Linux translator and affected input paths | Portable input and UI compiles, macOS translator | 3 |
| Skia drawing implementation | Drawing backend and its rendering workloads | Scene planning and application semantics compiles and device-free tests | 4 |
| Android surface lifecycle | Android host and affected lifecycle checks | Linux products and their tests | 6 |
| Linux DMA-BUF import | Linux integration and affected client and compositor checks | Android host and its shared Vulkan compilation | 6 |
| Public GPU device implementation | GPU backend and affected standalone and exchange fixtures | Desktop renderer compilation and independent renderer tests | 9 |

Compare actual compile, link and validation keys and run the affected
consumers. A combined interoperability test follows both participants.
Change a shared Vulkan capability used on Linux and Android as a positive
control and verify that both consumers see the change. Record missing
device evidence separately from build coverage.

## Phase 2 — Determine direct imports for each build

Use compiler-resolved direct dependency information with the exact target,
SDK, search paths, feature settings and generated sources of the build.
Validate the pinned toolchain's reporting against small compilations.
Where compiler output combines explicit imports with implicit dependencies,
use the compiler's active syntax and source locations to distinguish them.
Use Clang dependency information for module maps, includes and bridging
headers. Keep textual header ownership separate from Swift imports.

Resolve conditional compilation against the actual build. Check scoped,
attributed, implementation-only, testable, exported and generated imports.
Classify implicit runtime and overlay dependencies separately. Restrict
module discovery so an unrelated cached framework cannot change
`canImport`. Test its positive and negative cases. Reject incomplete
evidence for a supported target. A host never infers another role's result.

Keep the compiled interface verifier. Validate exported signatures,
generic constraints, serialized bodies, default arguments and re-exports
by loading public interfaces in a consumer environment with only supported
imports available. Include dependencies introduced by generated interfaces.

Gate with compiling fixtures. Accept a declared conditional import only
on its intended target. Reject an undeclared direct import even through
a permitted intermediary. Exercise an inactive branch, a missing generated
dependency, a leaking private type, a valid re-export and an intentional
link-only dependency. Preserve the compiler's original error when source
cannot be resolved. Retire the old source-line check at cutover.

## Phase 3 — Correct declarations and enforce domain rules

Split declarations by owning area with one assembled graph. Derive a
deterministic topological order and report cycles with the actual edges.
Keep tests, generators and host tools in their appropriate target contexts.
Migrate the application umbrella and compositor first, then all remaining
targets. Add real direct imports before pruning broad dependencies.
Recheck native linkage, resources and shared library units after pruning.

Reject unused import declarations for a target once every applicable
configuration has been checked. Express narrower conditions directly.
Retain necessary link, runtime and generation dependencies under their
own roles. An unresolved role cannot count as proof of non-use.

Encode the following rules against the graph, including indirect paths
where a domain must remain independently usable.

| Consumer | Required independence |
| --- | --- |
| Foundation and portable values | No application host, UI, desktop service or graphics backend |
| Portable frameworks, models and policy | No platform adapter, foreign protocol binding, concrete backend, integration or product assembly |
| Reusable backend | Only its contracts, required mechanisms and foreign dependencies. No host, platform integration, unrelated backend or desktop policy |
| Platform host lifecycle | No concrete drawing or device backend, presentation integration or product facade |
| Platform adapter | Only its declared platforms, capabilities and foreign dependencies |
| Integration | Only the declared participants and their required contracts and mechanisms. No unrelated host, backend or product assembly |
| Foreign binding | No framework policy, host, backend, compositor or shell |
| Desktop renderer and general GPU implementation | Neither depends on the other's programming model. Shared mechanisms depend on neither |
| Compositor policy | No Wayland, XCB, DRM, libinput or GPU implementation |
| UI controls and shell features | No native rendering, device or protocol dispatch |
| Production closure | No test helpers, harnesses or build-time generators at runtime |
| Public interface | Only reviewed public frameworks and supported system interfaces |

Check independent consumers as roots. Follow compile inputs, link units
and runtime loads separately, including native libraries reached through
a shared library. Test a forbidden indirect path and a forbidden link-only
path even when every direct import is declared. Accept a product that
assembles those participants through an allowed integration. Reject the
same dependency in the portable consumer or shared backend.

A public product may link a private implementation while exporting a
clean interface. A test may link two competing implementations.
A generator may run on the host while its output targets Android.
A product assembly point may select platform implementations. None of
these authorizes a reverse dependency.

Represent existing domain violations as exact paths or offending edges
with the owning migration phase and rationale. Reject new paths, wider
exceptions and obsolete entries. Delete each entry with its last use.
Direct import correctness and public interface checks admit no exemptions.

Gate on both roles building the corrected graph. Prove that a change in a
removed dependency leaves the unrelated consumer's compile key unchanged.
Verify that a real interface change invalidates the affected tasks and
that a native library change still reaches its link and test consumers.

## Phase 4 — Keep enforcement in ordinary work

Derive five views from the same evaluated declarations. Domain rules
govern allowed access. Compilation follows consumed modules, headers
and generated sources. Linking follows objects, libraries and flags.
Runtime assembly follows installed and dynamically discovered inputs.
Validation follows affected behavior, policy and test environments.
Explain each edge by view and verify both required and forbidden reachability.
An allowed import alone grants no basis to reuse a compiled object or
skip a test. Compare these views to the action inputs from Collider Phase 4.

Expose the graph, direct dependencies, shortest explanation paths, affected
products, public surface and native trust boundaries through Collider's
existing planning and diagnostic tooling. Produce deterministic machine
records and a concise human explanation naming the root, target, edge,
source location when known, rule and owner. Update the generated skill
with command changes.

Run declaration checks during planning, resolved checks with compilation
and aggregate coverage in hosted verification. Include policy, declaration,
toolchain and observation inputs in verification keys. Re-evaluate changed
policy against cached evidence without rebuilding unaffected frameworks.
Require attested results for every requested role before claiming coverage.
Keep BSP, SDK manifests, release payloads and development installation on
the same evaluated graph.

Gate on clean and cached builds, a policy-only change that rejects a
previously cached violation, and agreement between the installed product,
SDK consumer and graph report. Run Collider's Go tests and applicable
framework, SDK and sanitizer lanes. Transfer the durable enforcement rules
to [Collider architecture](../collider/collider-architecture.md#frameworks)
and the [independence fixtures](#independence-fixtures) to
[build qualification](../collider/collider-build-qualification.md#invalidation-matrix).
Continue shrinking the domain exceptions through system architecture Phase 10.
