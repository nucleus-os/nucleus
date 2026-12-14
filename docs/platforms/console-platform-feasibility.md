# Console platform feasibility

Status: deferred. Restricted qualification requires authorized access
to the target SDK and hardware. Public Windows experiments can proceed
independently. They confer no console support.

## Invariant

Qualify each console separately. A CPU architecture, graphics API or
Windows games header partition does not establish an executable ABI,
system library allowlist or supported Swift runtime. Keep proprietary
headers, libraries, signing material, tools and restricted evidence in
the authorized environment. Public builds and tests require none of them.

## Phase 1 — Establish the runtime boundary

Use an independent Swift fixture. Record the target triple, object and
link formats, calling conventions, startup, allocator, TLS, atomics,
unwinding, reflection, dynamic loading and runtime distribution terms.
Build the required Swift modules, concurrency, Dispatch and BlocksRuntime
from pinned sources. Verify module provenance and inspect the complete
link, including startup objects, transitive and delayed imports, ordinal
references and dynamic lookup. An exclusion list cannot prove permission.

The Linux experiment built Swift 6.4.3 Core, concurrency and static
Dispatch and BlocksRuntime for Windows x64 with local source changes.
The images still use Windows startup and system libraries. Modified clock
sources share a counter, worker monitoring changed and some pipe writes
are unsupported. Test suspend semantics, saturation, cancellation, crash
handling and I/O before adopting any changes. The [Proton scheduling
trial](../graphics/native-render-qualification.md#windows-graphics-experiments)
isolated a loader and fiber-local storage lock inversion during main
thread exit. The experimental Dispatch loop now drains work on the
original thread. Test queue ownership and wakeups in the target host.
Require the actual target link, platform validator and on-device runtime
tests. For Xbox use the authorized GDK target and libraries. Reject
desktop dependencies outside that target's contract.

## Phase 2 — Qualify the host and graphics integration

Prove suspend, resume, user changes, controller input, storage, memory
pressure and shutdown on hardware. Check resource budgets, shader formats,
presentation, device recovery and frame timing with the platform tools.
Reuse [D3D12](../graphics/d3d12-backend-plan.md) only where qualified.
A desktop swapchain or Dawn adapter needs independent target evidence.

## Phase 3 — Decide support

Run an unchanged Swift application through the target SDK and packaging
workflow. Require on-device behavior, validation and an authorized
maintenance path for the toolchain. Record supported features, explicit
exclusions and the decision in the appropriate environment. Reopen a
blocked gate when access, toolchain support or platform requirements
change. Keep native desktop, Web and mobile work independent.
