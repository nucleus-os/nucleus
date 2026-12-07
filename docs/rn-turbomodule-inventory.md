# RN TurboModule inventory

This inventory records the modules `ReactRuntimeHost::registerCoreTurboModules()`
registers and the groups still required. The source registry remains
authoritative.

## Registered

| Module | Ownership |
| --- | --- |
| `PlatformConstants` | Nucleus desktop-shaped constants |
| `DeviceInfo` | Nucleus live display metrics |
| `NucleusHostCommand` | embedding-host command seam |
| `AppState` | Nucleus lifecycle state |
| `SourceCode` | Nucleus source URL state without the dev-server stack |
| `Networking` | portable React Native module over Nucleus HTTP clients |
| `WebSocketModule` | portable React Native module over Nucleus WebSocket clients |
| `BlobModule` | Nucleus Blob contract shared with networking and WebSocket |
| `FileReaderModule` | Nucleus Blob reads |
| `NativePerformance` | portable React Native implementation |
| `ExceptionsManager` | portable implementation with Nucleus logging |
| `NativeDOM` | portable React Native implementation |
| `NativeMicrotasks` | portable React Native implementation |
| `NativeReactNativeFeatureFlags` | portable React Native implementation |
| `WorkletsModule` | Worklets UI runtime and scheduling |
| `ReanimatedModule` | Reanimated integration with Fabric |

Ordinary timer globals use the runtime timer registry. Animation-frame demand follows the [presentation clock contract](nucleus-runtime-architecture.md#react-native-animation-frames). The [networking plan](rn-networking-and-websocket-plan.md) owns the network modules' remaining Linux and Android qualification.

## Required next

1. `ImageLoader` lands with Phase 6 of the [React Native platform completion plan](react-native-platform-completion-plan.md), over the Nucleus image pipeline and cache.
2. The modules the `@nucleus-os` JavaScript packages already call: `WindowManager` and `Zoom` (`@nucleus-os/window`), `ContextMenuManager`, `AppMenuManager`, and the `OverlayHostView` component behind `Modal`, each over the NucleusUI window, menu, and popover services.
3. Appearance, clipboard, linking, keyboard, and accessibility receive owning platform services before registration; accessibility projects component props into the NucleusUI accessibility tree.
4. Development support (Metro loading, Fast Refresh, error overlays, reload) lands as one capability in Phase 2 of the [React Native SDK plan](react-native-sdk-plan.md), never as silent stubs. The JavaScript-only developer menu and `PerfOverlay`, which called `DevMenu` and `PerfOverlay` modules no native code registered, are removed.
5. The [development mode plan](react-native-development-mode-plan.md) completes `DevSettings`, registers `DevMenu` with a native developer menu, and adds the element inspector and React Native DevTools.

## Registration rule

Do not register a fake success implementation merely to satisfy `getEnforcing`. A module is either behaviorally implemented, deliberately absent so the first unsupported consumer fails clearly, or platform-inapplicable behind React Native's platform guard. Each addition includes a headless Hermes lookup and behavior test.
