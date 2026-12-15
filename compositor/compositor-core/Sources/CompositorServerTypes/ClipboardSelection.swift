/// A clipboard selection's data source, abstracted over the protocol that owns it
/// (wl_data_source or ext_data_control_source_v1) so the focus-gated wl_data_device
/// and the always-on ext-data-control manager project one shared selection.
@MainActor
package protocol SelectionSource: AnyObject {
    var selectionMimeTypes: [String] { get }
    /// Relay a receiving client's fd to the source (the data pipe). The source client
    /// writes + closes; this call owns the fd (dups or closes it).
    func sendSelection(mime: String, fd: Int32)
    /// The source is no longer the selection (it was replaced): notify its client so
    /// it can drop the source (wl_data_source.cancelled / ext_data_control_source.cancelled).
    func selectionCancelled()
}

/// An always-on observer of the clipboard selection (the ext-data-control manager),
/// re-projected on every change regardless of focus. Held weakly.
@MainActor
package protocol SelectionObserver: AnyObject {
    func clipboardSelectionChanged(_ source: (any SelectionSource)?)
}

/// The seat owns the selection. Transfers and peer notifications stay in the adapters.
@MainActor
package protocol ClipboardSelection: AnyObject {
    var currentSelection: (any SelectionSource)? { get }
    func addSelectionObserver(_ observer: any SelectionObserver)
    func setSelection(_ source: (any SelectionSource)?)
    func selectionSourceDestroyed(_ source: any SelectionSource)
}
