# React Native development mode plan

Status: active; Phases 1 through 4 are implemented, awaiting their gates.

## Invariant

A React Native application served by Metro has React Native's whole
development toolset on Nucleus, on macOS and Linux: every development module
the JavaScript calls does what its specification says, a developer menu opens
from the keyboard and from Metro, the element inspector picks and highlights
mounted views, and React Native DevTools attaches to the running Hermes
runtime for the console, sources and breakpoints, network, performance, and
the React panels. A development affordance either works end to end or is
absent; no module method returns without doing what it names.

Development mode is what a served application gets. A bytecode bundle registers
none of it, as today.

## Established state

[Phase 2 of the React Native SDK plan](react-native-sdk-plan.md) provides the
development loop this plan completes: loading from Metro with its progress
banner, Fast Refresh through React Native's HMR client, LogBox in a layer above
the application, reload from Metro's `/message` socket, `DevSettings.reload`,
and Command-R or Control-R, and the host log with stacks symbolicated through
`/symbolicate`.

- `DevSettings` is registered, but `onFastRefresh`, `setHotLoadingEnabled`,
  `setProfilingEnabled`, `toggleElementInspector`, `addMenuItem`, and
  `openDebugger` are empty. `setIsShakeToShowDevMenuEnabled` is empty
  correctly: no Nucleus host has a shake gesture.
- `@nucleus-os/app` had a JavaScript-only developer menu and a `PerfOverlay`
  module calling `DevMenu` and `PerfOverlay` native modules that were never
  registered, so every development-mode application failed before rendering.
  Both are removed.
- The development app container renders React Native's `DebuggingOverlay` and
  element `Inspector`, which need the `DebuggingOverlay` component and
  Fabric's point lookup; neither is wired.
- React Native's preset warns on deep `react-native/` imports in development.
  The `@nucleus-os/app` Babel configuration turns the warning off for the
  platform package's own files only, which are React Native's Nucleus
  implementation; application code keeps it.

## Phase 1 — Every development module method does what it names

- `setHotLoadingEnabled` enables or disables Fast Refresh through React
  Native's `HMRClient.enable` and `HMRClient.disable`, and the view remembers
  the choice across reloads of the same view.
- `onFastRefresh` clears a load error the view shows once an update applies.
- `toggleElementInspector` emits `toggleElementInspector`, which React
  Native's app container answers by showing or hiding its inspector.
- `addMenuItem` registers an item that Phase 2's menu shows; choosing it emits
  `didPressMenuItem` with its title.
- `setProfilingEnabled` starts and stops Hermes's sampling profiler and, on
  stop, writes the profile into the view's development storage and logs its
  path; React Native DevTools in Phase 4 supersedes it as the way to read a
  profile, and this stays the headless path an agent uses.
- `openDebugger` asks Metro to open React Native DevTools for this runtime
  through `/open-debugger`, once Phase 4 registers the runtime as a target;
  until then the method is absent from the registered module, so a call fails
  clearly instead of doing nothing.
- LogBox's "open in editor" reaches Metro's `/open-stack-frame` through the
  runtime's `fetch`, and is covered by the gate.

Gate: `ReactApplicationTests` serves the `counter` application and, through
`DevSettings`, disables Fast Refresh and observes an edit not apply, enables it
and observes the edit apply, toggles the inspector event, registers a menu item
and observes `didPressMenuItem`, and records a profile file. LogBox's editor
request reaches a stub `/open-stack-frame` route the test server records.

## Phase 2 — The developer menu

- The runtime registers React Native's `DevMenu` module: `show`, `reload`,
  `setHotLoadingEnabled`, and `setProfilingEnabled`, the last three sharing
  Phase 1's implementations.
- `ReactView` draws the menu natively as a NucleusUI layer above the
  application's surface, like its load error and LogBox layers: Reload, Open
  DevTools, Show or Hide Element Inspector, Enable or Disable Fast Refresh,
  Start or Stop Profiling, and the items `addMenuItem` registered.
- Command-D or Control-D opens it, as does Metro's `devMenu` command on the
  `/message` socket, which Metro's terminal sends for `d`. `DevMenu.show`
  opens it from JavaScript.

Gate: a test opens the menu by key, by `/message`, and by `DevMenu.show`, and
drives each item to its effect; reload remounts the surface, and the inspector
item produces the inspector's overlay.

## Phase 3 — The element inspector

- Fabric's point lookup (`findNodeAtPoint`) answers the inspector's
  `getInspectorDataForViewAtPoint` in surface coordinates, so a press in
  inspection mode names the component under it, its style, and its source
  location.
- The `DebuggingOverlay` component draws the highlight rectangles and trace
  updates React Native and React DevTools request, as a NucleusUI layer over
  the surface.
- Input in inspection mode goes to the inspector, not to the application,
  through the surface input path of the
  [platform completion plan](react-native-platform-completion-plan.md).

Gate: a test enables the inspector, presses the counter's button, and observes
the inspector name `Pressable` and highlight the button's frame; a
`DebuggingOverlay` highlight request draws its rectangle.

## Phase 4 — React Native DevTools

- Collider builds Hermes and ReactCommon twice per Linux target, as React
  Native does: a release build, which applications ship, and a development
  build with Hermes's debugger and React Native's inspector
  (`HERMES_ENABLE_DEBUGGER`, `REACT_NATIVE_DEBUGGER_ENABLED`). The native SDK
  carries both under `lib/rn/release` and `lib/rn/development`; debug Swift
  builds link the development build and release builds the release one, so a
  shipped application carries no debugger.
- The runtime host implements React Native's modern inspector targets
  (`HostTarget`, `InstanceTarget`, `RuntimeTarget`) for its Hermes runtime,
  so DevTools sees one page per `ReactView` and a reload as the same page.
- The view's development connection registers the device with Metro's
  `/inspector/device` socket through the runtime's WebSocket client, and
  `openDebugger` and the menu's Open DevTools ask Metro's `/open-debugger` to
  open React Native DevTools on it.
- DevTools' panels work against it: the console with the host log's
  messages, sources with breakpoints and stepping, the network panel over the
  runtime's network modules, the performance panel with frame timings and
  React's tracks, and the React components and profiler panels through
  React DevTools' Fusebox dispatcher, the `ReactDevToolsSettingsManager`
  module, which keeps React DevTools' settings in the view's development
  storage, and React Native's `ReactDevToolsRuntimeSettingsModule`. The
  network panel reads requests and WebSockets through React Native's
  `NetworkReporter`, and DevTools fetches sources and source maps through the
  page over the runtime's network transport.
- Pausing at a breakpoint stops only the runtime's JavaScript thread; the
  [JavaScript thread plan](react-native-javascript-thread-plan.md) Phase 3
  shows the paused overlay over the surface, and resuming from it continues.

Gate: a test attaches a Chrome DevTools Protocol client to the target Metro
lists for the view, sets a breakpoint in the counter's press handler, presses
the button, observes the pause with the source location and the paused
overlay, evaluates an expression in the paused frame, resumes, and observes
the press apply. A second test reads a network request and a console message
through the protocol.
