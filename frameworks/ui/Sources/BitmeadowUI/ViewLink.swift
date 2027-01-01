internal import ObjectLivenessC

/// A back reference to a view that reads as nil once the view is going away.
///
/// Like `weak`, it becomes nil the moment the final release begins, on any
/// thread and before `deinit` runs. Unlike `weak`, it allocates no side
/// table, which would move every later retain and release of the view out
/// of line. Use it for references that every view or container carries.
///
/// The link owns nothing, not even the view's memory. Whoever stores one
/// replaces it before that view's `deinit` returns. `View.deinit` does so for
/// its children, its layout store and its environment registration.
@safe struct ViewLink {
    private let address: UnsafeMutableRawPointer?

    @inline(always) init(_ view: View?) {
        unsafe address = view.map { unsafe Unmanaged.passUnretained($0).toOpaque() }
    }

    var view: View? {
        guard let address = unsafe address, let retained = unsafe bitmeadow_try_retain(address)
        else { return nil }
        return unsafe Unmanaged<View>.fromOpaque(retained).takeRetainedValue()
    }

    /// Visit the view without retaining it, for walks that climb to a root.
    /// Views are only destroyed on the main actor, so the view outlasts a
    /// body that releases nothing. It may already be past its last release,
    /// so the body must not keep it, only read it and update its state.
    @MainActor @inline(always)
    func borrow<Result>(_ body: (View) -> Result) -> Result? {
        guard let address = unsafe address else { return nil }
        return unsafe Unmanaged<View>.fromOpaque(address)._withUnsafeGuaranteedRef(body)
    }
}
