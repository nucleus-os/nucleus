import NucleusGeometry

struct LayoutDelivery {
    let parent: Int32
    /// The index among the parent's children, or -1 for the root.
    let native: Int32
    let frame: Placed
}

/// What one pass published, children before their parents. Structural edits
/// wait until delivery ends, so every node stays valid through it.
@MainActor
struct LayoutChanges: ~Copyable {
    let store: LayoutStore
    var entries = UniqueArray<LayoutRevision>()

    init(_ store: LayoutStore) { self.store = store }

    /// Give each view its frame. Siblings that only moved share one
    /// damaged range, which ends before any override can read or publish.
    func deliver(to root: View) {
        let context = root.uiContext
        context.withFrameDelivery(in: root.window) {
            var parentNode: Int32 = -1
            var parent: View?
            var run = View.TranslationRun()
            var previous: Int32 = -1
            let count = entries.count
            guard count > 0 else { return }
            var change = store.delivery(entries[0].node)
            for i in 0..<count {
                let current = change
                if i + 1 < count { change = store.delivery(entries[i + 1].node) }
                // The caller chose the root's frame.
                guard current.parent >= 0 else { continue }
                if current.parent != parentNode {
                    if let parent { parent.finishTranslations(&run) }
                    parentNode = current.parent
                    parent = store.view(parentNode)
                    previous = -1
                    context.selectDeliveryParent(parent)
                }
                let owner = parent!
                let index = Int(current.native)
                let view = store.view(entries[i].node)
                let continues =
                    previous >= 0 && current.native == previous + 1
                    || i + 1 < count && change.parent == parentNode
                        && change.native == current.native + 1
                previous = current.native
                if owner.isArrangedSubviewExiting(view) {
                    owner.finishTranslations(&run)
                    continue
                }
                #if LAYOUT_DIAGNOSTICS
                ViewLayoutDiagnostics.current.arrange(view)
                #endif
                if continues, type(of: view) == View.self,
                    owner.acceptTranslation(view, at: index, to: current.frame, run: &run)
                {
                    continue
                }
                owner.finishTranslations(&run)
                #if LAYOUT_PHASES
                let start = ContinuousClock.now
                #endif
                context.arrange(
                    view, at: index,
                    in: Rect(
                        x: current.frame.x, y: current.frame.y, width: current.frame.width,
                        height: current.frame.height))
                #if LAYOUT_PHASES
                ViewLayoutDiagnostics.current.arranging += start.duration(to: .now)
                #endif
            }
            if let parent { parent.finishTranslations(&run) }
        }
    }

    consuming func recycle() { store.recycle(entries) }

    #if LAYOUT_DIAGNOSTICS
    func record(in stats: ViewLayoutDiagnostics) {
        stats.changed += entries.count
    }
    #endif
}
