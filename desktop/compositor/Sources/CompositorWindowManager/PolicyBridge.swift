// `bitmeadow_compositor_window_manager_fullscreen_relinquish_plan` and
// Popup policy is implemented directly by `WindowManager`.
// protocol methods.

// wlr-layer-shell is served Swift-native (`BitmeadowWaylandRouter.ZwlrLayerSurface`):
// the role drives `LayerShellPolicy` in-process, so the former layer-shell host
// relay methods are gone — there is no binding or courier to bridge.
