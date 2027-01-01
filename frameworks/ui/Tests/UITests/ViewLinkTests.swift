import Dispatch
import Testing
import UITestSupport

@testable import BitmeadowUI

@MainActor
@Suite(.uiContext) struct ViewLinkTests {
    private final class Probe: View {
        var received = 0
        var onEnvironment: (() -> Void)?
        var onDestroy: (() -> Void)?

        override func environmentDidChange(_ changes: UIEnvironmentChanges) {
            received += 1
            onEnvironment?()
            super.environmentDidChange(changes)
        }

        isolated deinit { onDestroy?() }
    }

    private func toggleAppearance(of context: UIContext) {
        context.updateEnvironment(
            UIEnvironment(appearance: context.environment.appearance == .light ? .dark : .light))
    }

    /// Drop the last reference on another thread while the main actor
    /// waits, leaving a view whose release began and whose deinit has not.
    private func releaseElsewhere(_ view: consuming View) {
        nonisolated(unsafe) let reference = unsafe Unmanaged.passRetained(view)
        _ = consume view
        let released = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            unsafe reference.release()
            released.signal()
        }
        released.wait()
    }

    @Test func releaseOnAnotherThreadClearsLinksBeforeDestruction() async {
        let child = Probe()
        var destroyed = 0
        releaseElsewhere(
            {
                let parent = Probe()
                parent.onDestroy = { destroyed += 1 }
                parent.addArrangedSubview(child)
                return parent
            }())
        #expect(destroyed == 0)

        // Both the parent link and the environment registry can still see
        // the dying view. Neither may revive it.
        #expect(child.parentView == nil)
        toggleAppearance(of: child.uiContext)
        #expect(child.received == 1)
        child.layoutStyle = LayoutStyle(width: .points(20))
        child.layoutIfNeeded()

        while destroyed == 0 { await Task.yield() }
        #expect(child.parentView == nil)
        let next = View()
        next.addArrangedSubview(child)
        #expect(child.parentView === next)
    }

    @Test(arguments: [false, true]) func reparentBeforeTheOldParentFinishesDestruction(
        arranged: Bool
    ) async {
        let branch = View(flow: .row)
        let leaf = View()
        branch.addArrangedSubview(leaf)
        var destroyed = false
        releaseElsewhere(
            {
                let parent = Probe()
                parent.onDestroy = { destroyed = true }
                parent.addArrangedSubview(branch)
                parent.arrange(in: Rect(width: 120, height: 24))
                return parent
            }())
        #expect(!destroyed && branch.superview == nil)

        let next = View(flow: .row)
        if arranged { next.addArrangedSubview(branch) } else { next.addSubview(branch) }
        #expect(branch.superview === next)
        #expect(next.arrangedSubviews.count == (arranged ? 1 : 0))
        while !destroyed { await Task.yield() }
        #expect(branch.superview === next)
        #expect(next.arrangedSubviews.count == (arranged ? 1 : 0))
        #expect(leaf.layoutRoot === (arranged ? next : branch))
    }

    @Test func destroyedViewIsAbsentFromItsOwnLinks() {
        let child = View()
        var seen: View? = child
        do {
            let parent = Probe()
            parent.addSubview(child)
            parent.onDestroy = { seen = child.parentView }
            #expect(child.parentView === parent)
        }
        #expect(seen == nil)
        #expect(child.parentView == nil)
    }

    @Test(arguments: [false, true]) func deepTreeReleasesWithoutExhaustingTheStack(
        arranged: Bool
    ) {
        var destroyed = 0
        do {
            var root = View()
            for level in 0..<50_000 {
                let parent: View
                if level % 10_000 == 0 {
                    let probe = Probe()
                    probe.onDestroy = { destroyed += 1 }
                    parent = probe
                } else {
                    parent = View()
                }
                if arranged { parent.addArrangedSubview(root) } else { parent.addSubview(root) }
                root = parent
            }
            #expect(destroyed == 0)
        }
        #expect(destroyed == 5)
    }

    @Test func viewReleasedDuringNotificationIsNotNotified() {
        // Start with an empty registry. Reused slots in the shared suite
        // context can put the second callback ahead of the first.
        let context = UIContext(services: .inMemory(), runtimeHost: .inMemory())
        let first = context.construct { Probe() }
        var second: Probe? = context.construct { Probe() }
        var notified = false
        second?.onEnvironment = { notified = true }
        first.onEnvironment = { second = nil }
        toggleAppearance(of: context)
        #expect(first.received == 1)
        #expect(second == nil)
        #expect(!notified)
    }
}
