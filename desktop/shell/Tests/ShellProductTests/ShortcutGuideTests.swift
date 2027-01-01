import BitmeadowUI
import UITestSupport
import Testing

@testable import ShellProduct

@MainActor
@Suite(.uiContext) struct ShortcutGuideTests {
    private func list(_ view: ShellFeedbackView) throws -> ScrollView {
        try #require(view.subviews.compactMap { $0 as? ScrollView }.first)
    }

    @Test func theActionGuideBelongsToOneList() throws {
        let first = ShellFeedbackView()
        let second = ShellFeedbackView()
        for view in [first, second] {
            view.frame = Rect(width: 420, height: 160)
            view.showHotkeys([("F1", "Help"), ("Esc", "Close")])
            view.layoutIfNeeded()
        }
        let other = try #require(try list(second).documentView?.arrangedSubviews.first)
        let fixed = other.arrangedSubviews[1].frame
        first.showHotkeys([("F1", "Help"), ("Super + Shift + X", "Close")])
        first.layoutIfNeeded()
        let rows = try #require(try list(first).documentView?.arrangedSubviews)
        let action = rows[0].arrangedSubviews[1]
        #expect(action.frame.x > fixed.x)
        #expect(action.frame.x == rows[1].arrangedSubviews[1].frame.x)
        #expect(rows[1].accessibilityLabel == "Super + Shift + X — Close")
        #expect(first.accessibilityChildren?.count == 3)
        first.frame.width = 210
        first.layoutIfNeeded()
        #expect(action.frame.x <= (210 - 32 + 12) / 2)
        #expect(action.frame.x == rows[1].arrangedSubviews[1].frame.x)
        #expect(action.frame.width > 0)
        #expect(other.arrangedSubviews[1].frame == fixed)
        first.layoutDirection = .rightToLeft
        first.layoutIfNeeded()
        #expect(action.frame.x == 0)
        #expect(rows[1].arrangedSubviews[0].frame.x > action.frame.x)
    }

    @Test func textScaleAndOverflowKeepTheLastActionReachable() throws {
        let view = ShellFeedbackView()
        view.frame = Rect(width: 420, height: 160)
        view.showHotkeys((1...32).map { ("F\($0)", "Run command \($0)") })
        view.layoutIfNeeded()
        let list = try list(view)
        let rows = try #require(list.documentView?.arrangedSubviews)
        #expect(rows.count == 32)
        let before = rows[0].arrangedSubviews[1].frame.x
        let old = view.uiContext.environment
        defer { view.uiContext.updateEnvironment(old) }
        view.uiContext.updateEnvironment(UIEnvironment(textScale: 1.75))
        view.layoutIfNeeded()
        let last = try #require(rows.last)
        #expect(rows[0].arrangedSubviews[1].frame.x > before)
        #expect(rows[0].arrangedSubviews[1].frame.x == last.arrangedSubviews[1].frame.x)
        #expect(list.contentSize.height >= last.frame.y + last.frame.height)
        list.contentOffset = Point(x: 0, y: list.contentSize.height)
        #expect(list.contentOffset.y > 0)
        #expect(list.contentOffset.y + list.bounds.height >= last.frame.y + last.frame.height)
        view.showWindowMenu(capabilities: 1) { _ in }
        view.layoutIfNeeded()
        #expect(list.superview == nil)
        #expect(view.accessibilityChildren?.count == 2)
    }
}
