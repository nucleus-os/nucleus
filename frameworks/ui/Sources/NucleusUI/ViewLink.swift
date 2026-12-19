internal import ObjectLivenessC

/// A back reference to a view that reads as nil once the view is going away.
///
/// Like `weak`, it becomes nil the moment the final release begins, on any
/// thread and before `deinit` runs. Unlike `weak`, it allocates no side
/// table, which would move every later retain and release of the view out
/// of line. Use it for references that every view or container carries.
///
/// The unowned reference keeps the address valid: it holds the memory of a
/// destroyed view, though not its contents, until the link is replaced.
@safe struct ViewLink {
    private unowned let memory: View?
    private let address: UnsafeMutableRawPointer?

    init(_ view: View?) {
        memory = view
        unsafe address = view.map { unsafe Unmanaged.passUnretained($0).toOpaque() }
    }

    var view: View? {
        // Reading the unowned reference would trap after the last release.
        // This retain is atomic with that release and fails instead.
        guard let address = unsafe address, let retained = unsafe nucleus_try_retain(address)
        else { return nil }
        return unsafe Unmanaged<View>.fromOpaque(retained).takeRetainedValue()
    }
}
