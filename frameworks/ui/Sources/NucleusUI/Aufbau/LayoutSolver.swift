/// The entry points from views into layout.
@MainActor
enum LayoutSolver {
    /// Queries the outer size and baselines without changing published results.
    static func measure(_ view: View, proposal: LayoutProposal = .init()) -> Metrics {
        let attachment = view.ensureLayoutAttachment()
        return attachment.store.measure(attachment.token, proposal)
    }

    /// Publishes parent-local results and returns each changed identity once.
    /// First placement reports the entire tree. A clean pass reports nothing.
    @discardableResult
    static func layout(_ root: View, proposal: LayoutProposal = .init()) -> LayoutChanges {
        let attachment = root.ensureLayoutAttachment()
        return attachment.store.layout(attachment.token, proposal)
    }
}
