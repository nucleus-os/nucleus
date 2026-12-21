# Application framework architecture

## Invariant

Nucleus applications describe their controls and visual identity once.
NucleusUI owns the native view hierarchy. Each host connects that hierarchy
to the operating system's windows, event loop, text input, accessibility
and presentation. A Linux application is a Wayland client. It can run
without the Nucleus compositor or its desktop shell.

## Ownership

| Owner | Responsibility |
| --- | --- |
| Nucleus product | Select a platform host for application launch |
| NucleusApp | Application vocabulary, launch sequence and scene lifecycle |
| NucleusUI | View identity, layout, interaction, text editing and semantic state |
| Host | Native windows, platform events, input methods, clipboard, accessibility integration and frame targets |
| Render infrastructure | Retained state, drawing, synchronization and presentation to the supplied target |

The [runtime graph](../architecture/nucleus-runtime-architecture.md#package-graph) names
the current modules. The application umbrella installs a default host
when one has not already been supplied. A host that owns the process
loop can supply its own integration. The [desktop shell](../desktop/shell/shell-architecture.md)
uses the shared Linux client infrastructure and owns its loop.

## Behavior across hosts

Use the [UI API](ui/nucleus-ui-api-contract.md), [graphics contract](ui/nucleus-ui-graphics-contract.md)
and [authoring model](ui/ui-authoring-model.md) for portable behavior.
Keep view geometry in logical coordinates. Apply the host's scale at
the rendering boundary. Preserve text composition, native shortcuts,
scroll phases and focus through the platform event path. Project the
semantic tree through the [accessibility adapter](ui/accessibility-architecture.md).
Keep device handles and presentation leases within their owning lifetime.

On macOS the AppKit host supplies native window integration and Metal
presentation. The Linux host shares the Wayland client stack with the
shell. Android integrates the render core through its own lifecycle and
surface host. These paths have different qualification coverage. Check
the [execution index](../README.md#active-execution-plans) for outstanding
capabilities and proposed platforms. The [NitroUI integration](nitro-ui/nitro-ui-native-integration-plan.md)
describes future mixed authoring over NucleusUI.

### Returning application launch

On Android the UI looper enters the consumer synchronously. The
[launch scope](../../frameworks/application/Sources/NucleusApp/PlatformAppHost.swift)
belongs to one host and consumes it before constructing the app. A nested
entry cannot take that host. Missing, repeated or failed launch tears
down the attempted scenes and returns the error to the initiating host.
A later invocation can start an independent window. Surface replacement
keeps the existing application and its root.

### Planned screen navigation

The [application navigation plan](application-navigation-plan.md) places
screen history and transitions inside the window's NucleusUI tree. Hosts
route system back, activation and native presentation to the window.
Ordinary screen changes reuse its presentation surface. Surface replacement
preserves the live hierarchy while window disconnect ends its lifetime.

### Planned browser integration

The [Web host](../platforms/web/nucleus-web-platform-plan.md#phase-3--return-control-to-the-host)
uses the same NucleusApp lifecycle, NucleusUI tree and responder chain.
Retain scene ownership when launch returns. A synchronous user activation
can initiate an operation whose eventual success, denial or cancellation
arrives after the scene changes. Revalidate identity on completion.
Keep document attachment, JS references, editable elements and canvas
lifetimes in adapters. Verify the lifecycle before selecting a renderer.

## Verification

Test portable layout, editing, invalidation and accessibility semantics
independently of a display. Use host fixtures for input method composition,
clipboard, focus changes, accessibility actions, scale changes and window
teardown. Use physical devices for display and input claims. A screenshot
alone cannot establish interaction fidelity.

Compare equivalent application workloads at matched quality. Record cold
launch, steady memory, scroll pacing and energy with the toolchain and
device. Separate native host behavior from rendering and application work.
Use a standalone [SDK consumer](../distribution/swift-sdk-distribution.md) to verify
that examples use supported products and require no checkout access.
