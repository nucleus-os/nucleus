import BitmeadowGeometry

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
            var parent: NodeView?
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
                    parent?.borrow { $0.finishTranslations(&run) }
                    parentNode = current.parent
                    parent = store.view(parentNode)
                    previous = -1
                    parent?.borrow { context.selectDeliveryParent($0) }
                }
                let continues =
                    previous >= 0 && current.native == previous + 1
                    || i + 1 < count && change.parent == parentNode
                        && change.native == current.native + 1
                previous = current.native
                let child = store.view(entries[i].node)
                parent!.borrow { owner in
                    child.borrow { view in
                        owner.deliver(view, current, continues: continues, run: &run)
                    }
                }
            }
            parent?.borrow { $0.finishTranslations(&run) }
        }
    }

    consuming func recycle() { store.recycle(entries) }

    #if LAYOUT_DIAGNOSTICS
    func record(in stats: ViewLayoutDiagnostics) {
        stats.changed += entries.count
    }
    #endif
}

extension View {
    @inline(always)
    fileprivate func deliver(
        _ child: View, _ delivery: LayoutDelivery, continues: Bool, run: inout TranslationRun
    ) {
        if isArrangedSubviewExiting(child) {
            finishTranslations(&run)
            return
        }
        #if LAYOUT_DIAGNOSTICS
        ViewLayoutDiagnostics.current.arrange(child)
        #endif
        let frame = delivery.frame
        if continues, type(of: child) == View.self,
            acceptTranslation(child, at: Int(delivery.native), to: frame, run: &run)
        {
            return
        }
        finishTranslations(&run)
        #if LAYOUT_PHASES
        let start = ContinuousClock.now
        #endif
        uiContext.arrange(
            child, in: Rect(x: frame.x, y: frame.y, width: frame.width, height: frame.height))
        #if LAYOUT_PHASES
        ViewLayoutDiagnostics.current.arranging += start.duration(to: .now)
        #endif
    }
}
