# React Native platform completion plan

Status: active. Phases 1 through 3 are complete; Phases 4 through 6 are implemented, awaiting their gates; Phase 7 follows Phase 2 of the NucleusUI desktop foundations plan, and Phase 8 follows its Phase 1.

## Invariant

A React Native application on Nucleus renders, scrolls, takes input, and edits
text with the behavior React Native specifies, through NucleusUI's own views
and services. Every prop a registered component accepts reaches its NucleusUI
view, every native interaction reaches JavaScript through Fabric's event
emitters, and every command React dispatches reaches the component it names.

- A registered component is complete: its props, events, state, and commands
  are implemented, or the component is not registered and React Native's
  unimplemented-view fallback names it. Nothing mounts as a plain `View`
  standing in for a component it does not implement.
- One translation of each Fabric prop set feeds every path that applies it:
  the mount, Reanimated's synchronous updates, and text measurement and
  drawing. Two paths never interpret the same prop differently.
- React Native components map onto NucleusUI's existing views (`ScrollView`,
  `TextField`, `TextView`, `ImageView`) and extend them where React Native
  needs more; no React Native-only scroller, editor, or decoder is added.
- Input follows React Native's iOS surface touch handler: one handler at the
  surface root hit-tests the mounted component views and dispatches touch and
  pointer events, and the JavaScript responder decides whether a native
  scroll may take a gesture. React Native Gesture Handler's gestures are
  NucleusUI gesture recognizers, resolved by NucleusUI's rules.

## Phase 1 — Apply every view prop

Status: complete. `ComponentViewTests` and NucleusUI's `ViewStyleTests` passed
the gate in protected-main run 47876933885 on `6f231fa7`.

- **Mount.** The view snapshot carries the resolved `ViewProps`: opacity,
  transform, background color, per-side border widths and colors, per-corner
  radii, `overflow`, box shadows, `pointerEvents`, `hitSlop`, and
  `backfaceVisibility`. Updates apply the changed props only.
- **NucleusUI.** `View` gains per-corner radii and per-side borders as public
  API with doc comments; the layer model already carries `CornerRadii`.
  `cornerRadius` and `border` are replaced, not kept beside the new
  properties.
- **Synchronous updates.** `schedulerShouldSynchronouslyUpdateViewOnUIThread`
  applies Reanimated's prop updates to the mounted view through the same
  translation, on the main actor, coalesced into the frame being presented.

Gate: on every lane that builds React Native, a test commits a styled view and
observes each property on its NucleusUI view, updates one prop and observes
only that change, and runs a Reanimated opacity and transform animation whose
values reach the view on successive presentation frames.

## Phase 2 — Deliver input to JavaScript

Status: complete. `ComponentViewTests` passed the gate in protected-main run 47876933885 on `6f231fa7`.

- **Surface touch handler.** The surface root receives the window's pointer
  events, hit-tests the component views in surface coordinates honoring
  `pointerEvents` and `hitSlop`, and dispatches React Native touch events
  (`touches` and `changedTouches` with timestamps and identifiers) and W3C
  pointer events through the target's `ViewEventEmitter`. Mouse movement
  produces pointer move, enter, and leave for hover.
- **Responder.** `schedulerDidSetIsJSResponder` records whether JavaScript
  holds the responder and whether it blocks native responders; a native
  gesture that takes over cancels the JavaScript touch.
- **Cursor.** The `cursor` style sets the NucleusUI cursor over the view.

Gate: a test drives pointer events through a surface and observes
`Pressable`'s `onPressIn`, `onPress`, and `onPressOut`, a press cancelled by
leaving the view, hover enter and leave, and a view with
`pointerEvents="none"` passing the event to the view beneath.

## Phase 3 — Scroll

Status: complete. `ComponentViewTests` and `ReactApplicationTests`, including
the thousand-row `FlatList` and LogBox naming `Greeting.tsx`, passed the
runtime lane on Linux arm64.

- **Component view.** The scroll view mounts as NucleusUI's `ScrollView`, its
  content container as the document view. Content size comes from Fabric
  layout, and `contentOffset`, `horizontal`, `scrollEnabled`, indicator
  visibility, `pagingEnabled` and snap offsets (as scroll detents), and
  content insets come from props.
- **Events and state.** Offset changes emit `onScroll` at the requested
  throttle with React Native's scroll event payload, plus the drag and
  momentum begin and end events, and update the scroll view's Fabric state so
  hit testing and layout see the offset.
- **Commands.** `schedulerDidDispatchCommand` delivers commands to the
  component view a tag names; the scroll view implements `scrollTo`,
  `scrollToEnd`, and `flashScrollIndicators`.
- **Gestures.** A scroll that starts while JavaScript holds a press cancels
  the press unless JavaScript blocks native responders.

`onScroll` follows the iOS throttle: a throttle of a frame or less sends
every change, each drag and momentum boundary and each command lets the next
event through, and when scrolling stops JavaScript learns the resting offset
even if the throttle held back the last move.

Gate: a `FlatList` of a thousand rows scrolls by wheel and drag, renders new
rows as `onScroll` advances its window, and moves on `scrollToIndex`; a drag
that begins on a `Pressable` row scrolls and fires no press. The served
application test's build-error step also requires LogBox to name
`Greeting.tsx` again.

## Phase 4 — Render text faithfully

- **Runs.** A paragraph mounts as attributed text, one run per fragment with
  its font, weight, style, color, background, decoration, letter spacing, and
  line height. Measurement and drawing take their paragraph attributes from
  one translation, so `numberOfLines` and ellipsizing agree.
- **Pressable runs.** A press inside a paragraph dispatches to the event
  emitter of the fragment under the pointer, so nested `<Text onPress>` spans
  respond.
- **Selection.** `selectable` text supports NucleusUI selection and copy.

Gate: a mixed-style paragraph draws each run with its attributes; measured and
drawn line counts match with and without `numberOfLines`; a press on a nested
span fires only that span's handler; selected text copies to the pasteboard.

## Phase 5 — Edit text

- **Component.** Fabric registers React Native's iOS text-input shadow node,
  whose C++ is platform-neutral, measured through the Nucleus text layout
  manager. A single-line input mounts as NucleusUI's `TextField` (secure when
  `secureTextEntry`), a multiline input as `TextView`.
- **Props and events.** Value, placeholder and its color, editability,
  maximum length, auto-focus, selection, and the return key behavior apply;
  `onChange`, `onChangeText`, `onSelectionChange`, `onFocus`, `onBlur`,
  `onSubmitEditing`, `onKeyPress`, and `onContentSizeChange` are emitted.
  Controlled values reconcile through the event count, so JavaScript never
  overwrites text the user typed after the value it is answering.
- **Composition.** Marked text from an input method is shown but not
  committed to JavaScript until the input method commits it.
- **Commands.** `focus`, `blur`, and `setTextAndSelection`.

Gate: a test types into a controlled input and observes each change round-trip
without lost keystrokes under JavaScript latency; a preedit sequence emits one
change on commit; `focus` and `blur` move NucleusUI focus; a multiline input
grows and reports its content size.

## Phase 6 — Load images through the image pipeline

- **Sources.** NucleusUI's image pipeline resolves file, `data:`, and
  remote sources off the main actor into encoded content and the pixel size
  the image's header states; the renderer stays the only decoder. A remote
  source carries its request headers, which are part of the image's
  identity, and a cache policy (`useCache`, `reload`, `cacheOnly`) the
  pipeline applies to its cache of resolutions. Remote sources fetch
  through a `RemoteImageLoader` the transport's owner installs: the React
  Native runtime installs its HTTP transport, so images share JavaScript's
  cookies and redirect policy. `nucleus-react bundle` writes each required
  asset beside the bundle, where React Native's iOS asset resolver looks
  for it; a served application's assets come from the development server.
- **Props and events.** The source Fabric's state chose for the view's size
  and scale, with its `headers` and `cache`, `resizeMode`, `tintColor`,
  `blurRadius`, and `defaultSource` apply; `onLoadStart`, `onLoad` with the
  image's size, `onError`, and `onLoadEnd` are emitted.
- **Module.** `ImageLoader` implements `getSize`, `getSizeWithHeaders`,
  `prefetchImage`, and `queryCache` over the same pipeline.
- **Outside this phase.** `onProgress`, `capInsets`,
  `loadingIndicatorSource`, and `fadeDuration` are not applied, and the
  renderer draws a JPEG without its EXIF orientation.

Gate: a test loads an image from a local HTTP server, a `data:` URI, and a
bundled asset, observes each load event with the decoded size, observes
`onError` for a missing resource, and observes a second request served from
the cache.

## Phase 7 — Recognize gestures with React Native Gesture Handler

`react-native-gesture-handler` 3.5.1, which the workspace pins, works on
Nucleus with its JavaScript unmodified, over the gesture recognizers of
Phase 2 of the
[NucleusUI desktop foundations plan](nucleus-ui-desktop-foundations-plan.md),
as its iOS implementation works over UIKit's.

- **Handlers are recognizers.** Tap, long press, pan, fling, pinch,
  rotation, and hover handlers map onto NucleusUI's recognizers, and manual
  and native-view handlers are custom recognizers, as on iOS. Gesture
  Handler's simultaneous, require-to-fail, and blocking relations become
  recognizer relations, so its gestures and NucleusUI's scroll views,
  controls, and drag interactions resolve by one set of rules.
- **Module and components.** `RNGestureHandlerModule` is a TurboModule of the
  React Native runtime beside Reanimated's modules, because the library
  resolves it through `TurboModuleRegistry`. `RNGestureHandlerDetector`,
  `RNGestureHandlerButton`, and `RNGestureHandlerRootView` are registered with
  their props, events, and state, and the detector uses the library's shared
  shadow node.
- **Worklets.** `installUIRuntimeBindings` installs the library's
  `RNGHRuntimeDecorator` into Reanimated's UI runtime, and gesture events
  reach worklet callbacks through Reanimated's Fabric event listener,
  synchronously on the main actor where the UI runtime runs, so a gesture
  drives shared values while the JavaScript thread is blocked.
- **JavaScript's responder.** A recognizer that begins cancels the JavaScript
  touch beneath it through the surface touch handler of Phase 2, and a
  JavaScript responder that blocks native responders keeps recognizers from
  beginning, as on iOS.

Gate: on macOS and Linux x86_64, tests drive pointer, touch, and trackpad
events through a surface and observe tap, long press, pan, fling, pinch, and
rotation reaching their worklet callbacks on the UI runtime and moving a
Reanimated shared value while the JavaScript thread is blocked; simultaneous,
require-to-fail, and blocking relations resolving as Gesture Handler
documents them; a horizontal pan inside a vertical `ScrollView` taking only
horizontal drags; a `Pressable` press cancelled when a pan activates;
`Swipeable` opening and closing a row; and a trackpad pinch arriving as a
pinch gesture with its scale.

## Phase 8 — Deliver keys and focus to views

React Native's `View` key and focus props work on Nucleus, so an application,
or a game, reads the keyboard outside a text input.

- **Focus.** A view with `focusable` or a `tabIndex` joins NucleusUI's focus
  traversal, takes focus from a click and from Tab, and emits `onFocus` and
  `onBlur`.
- **Keys.** A key the keymap of Phase 1 of the
  [NucleusUI desktop foundations plan](nucleus-ui-desktop-foundations-plan.md)
  does not bind reaches the focused view as `onKeyDown` and `onKeyUp`, after
  `onKeyDownCapture` and `onKeyUpCapture` on its ancestors, then bubbles. Each
  event carries `key`, the layout-independent `code`, and the modifier flags,
  as React Native's `KeyEvent` defines them.

Gate: a test focuses a `focusable` view by Tab and by click and observes
`onFocus`; observes a key press in an ancestor's `onKeyDownCapture` before the
target's `onKeyDown`, then `onKeyUp`; observes `code` `KeyW` for the key in
that position on a French layout; observes a key the keymap binds never
reaching the view; and observes `onBlur` when focus moves away.
