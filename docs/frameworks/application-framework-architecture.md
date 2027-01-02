# Application framework architecture

## Invariant

Bitmeadow applications describe their controls and visual identity once.
BitmeadowUI owns the native view hierarchy. Each host connects that hierarchy
to the operating system's windows, event loop, text input, accessibility
and presentation. A Linux application is a Wayland client. It can run
without the Bitmeadow compositor or its desktop shell.

## Ownership

| Owner | Responsibility |
| --- | --- |
| Bitmeadow product | Select a platform host for application launch |
| BitmeadowApp | Application vocabulary, launch sequence and scene lifecycle |
| BitmeadowUI | View identity, layout, interaction, text editing and semantic state |
| Host | Native windows, platform events, input methods, clipboard, accessibility integration and frame targets |
| Render infrastructure | Retained state, drawing, synchronization and presentation to the supplied target |

The [runtime graph](../architecture/bitmeadow-runtime-architecture.md#package-graph) names
the current modules. The application umbrella installs a default host
when one has not already been supplied. A host that owns the process
loop can supply its own integration. The [desktop shell](../desktop/shell/shell-architecture.md)
uses the shared Linux client infrastructure and owns its loop.

## Apple API alignment

Start a public API review with the closest Apple operation. Match its Swift
vocabulary, defaults, ownership and observable behavior when the same
operation makes sense on every supported host. Use UIKit for view and
control interactions, AppKit for desktop behavior, Core Animation for
retained presentation and Foundation for data and resources. When the
frameworks disagree, choose the reference for the operation and exercise
the difference in an external Swift client. Prefer a distinct name when
the familiar one would promise a different result.

Keep unprefixed Swift names, typed actions and the existing actor and
renderer boundaries. A new spelling alone does not justify a second
entry point. Before replacing a published operation, identify the callers,
test the observable difference and migrate the SDK documentation, skill,
fixtures and consumers together. Keep the independent samples on the
published SDK they exercise.

### Public surface review

The baseline is SDK 0.0.5, [since deleted](../distribution/swift-sdk-distribution.md#decisions).
The table groups application-facing types by the decision an author makes.
Use the [UI contract](ui/bitmeadow-ui-api-contract.md) for exact semantics.

| Bitmeadow surface | Apple reference | Decision and consumer check |
| --- | --- | --- |
| `App`, `Scene`, `SceneBuilder`, `WindowGroup` | SwiftUI scene declaration | Keep the small declarative entry point. Each window builds a retained root in its own context. Open two windows and verify independent focus and state. |
| `Application`, `WindowScene`, `Window`, `Responder`, `Menu` | AppKit windows, first responder and command routing | Keep activation and key-window behavior with the host. Check the same action from a menu and keyboard through [desktop foundations](ui/bitmeadow-ui-desktop-foundations-plan.md). |
| `ViewController`, `View` | AppKit content controllers and UIKit containment | Reuse the existing controller. Loading, appearing and layout callbacks exist. Check their order on replacement before promising child containment or disappearance hooks. A plain root remains valid. |
| `View`, `LayoutStyle`, `LayoutGrid`, `LayoutConstraints` | AppKit stack sizing, UIKit arranged membership | Start with the [layout comparison](ui/native-layout-qualification.md#application-layout-comparison). Resolve hierarchy differences before adopting a public `StackView` name. |
| `Control`, `Button`, `Slider`, gesture recognizers | UIKit primary actions and recognizers | Check one activation per pointer, keyboard or accessibility action. `Button.onPress` forwards to the primary action with a typed sender. Require competing gestures to resolve before activation. |
| `Label`, `TextField`, `TextView`, pasteboard | UIKit text input, AppKit editing commands | Keep marked text distinct from a committed edit. Programmatic assignment and composition both reach `onChange`. Exercise cancellation and reopening in Cape Solis before designing an autosave event. |
| `ScrollView`, `ListView`, `VirtualGridView`, `CollectionSnapshot` | AppKit scroll documents and UIKit diffable collections | Preserve item identities and the visible anchor through insertions and resizing. Use Field Notes to exercise selection and recycled accessibility items. |
| `UIEnvironment`, `Palette`, `SceneInsets`, `AccessibilityProperties` | UIKit traits and safe areas, AppKit appearance | Test increased text size, contrast, keyboard obstruction and focus in the same retained hierarchy. Keep the illustration full bleed while interactive controls remain reachable. |
| `View.animate`, `AnimationHandle`, `FrameRequest` | Core Animation model and presentation values, display links | Keep renderer interpolation separate from main-actor value updates. Value animations already have repeat and autoreverse. Check reduced motion, interruption and pause before expanding the retained API. |
| `UIHostServices`, `WebResources`, package resources | Foundation bundles and application directories | Check a named image and a text file from one declared package. Preserve browser storage semantics and private directories. Do not expose a fictitious writable file URL. |

Check the selected SDK before using new features. BitmeadowUI tracks model
reads with Swift Observation on native targets and today's single-threaded
browser runtime. The [threaded application check](../platforms/web/web-platform-qualification.md#application-module-availability)
uses the same registrar with pthread mutexes on wasm32.
Keep model tracking on the UI owner and publish immutable drawing state.
Views that conform to `ViewPropertyUpdating` observe their models in
[property updates](ui/bitmeadow-ui-api-contract.md#automatic-observation).
Layout and drawing consume the resulting retained values. The application
owns its model and each view owns its registration. The explicit
transaction observation helper remains package-only.

## Behavior across hosts

Use the [UI API](ui/bitmeadow-ui-api-contract.md), [graphics contract](ui/bitmeadow-ui-graphics-contract.md)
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
describes future mixed authoring over BitmeadowUI.

### Scene registration and attachment

The [host lifetime](../../frameworks/application/Sources/BitmeadowApp/PlatformAppHost.swift)
owns one application, its ordered window group declarations and the next
scene identity. Registration walks the body once and retains factories.
Each attachment consumes an identity before invoking user code. The
factory builds its root inside fresh UI and visual contexts. Detaching
the host releases the factories and application after scene teardown.

Eager launch attaches every declaration before handing control to the
host. Failure rolls back the launch. The [UIKit delegate](../../platforms/ios/Sources/UIKitHost/UIKitSceneDelegate.swift)
instead connects the default group per native session. A rejected
connection leaves existing scenes intact. A disconnected session cannot
reactivate its old output. A later connection gets a new identity even
when UIKit restores the same session.

### Returning application launch

On Android the UI looper enters the consumer synchronously. The
[launch scope](../../frameworks/application/Sources/BitmeadowApp/PlatformAppHost.swift)
belongs to one host and consumes it before constructing the app. A nested
entry cannot take that host. Missing, repeated or failed launch tears
down the attempted scenes and returns the error to the initiating host.
A later invocation can start an independent window. Surface replacement
keeps the existing application and its root.

### Planned screen navigation

The [application navigation plan](application-navigation-plan.md) places
screen history and transitions inside the window's BitmeadowUI tree. Hosts
route system back, activation and native presentation to the window.
Ordinary screen changes reuse its presentation surface. Surface replacement
preserves the live hierarchy while window disconnect ends its lifetime.

### Planned browser integration

The [Web host](../platforms/web/bitmeadow-web-platform-plan.md#phase-3--return-control-to-the-host)
uses the same BitmeadowApp lifecycle, BitmeadowUI tree and responder chain.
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
Use the [samples](https://github.com/bitmeadowhq/samples) to verify
that examples use supported products and require no checkout access.
