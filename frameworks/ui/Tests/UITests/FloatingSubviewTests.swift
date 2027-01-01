import UITestSupport
import Testing

@testable import BitmeadowUI

/// Views that stay in step with a scroll view, and where they take the pointer.
@MainActor
@Suite(.uiContext) struct FloatingSubviewTests {
    private func makeScroll() -> (ScrollView, View) {
        let scroll = ScrollView()
        scroll.frame = Rect(x: 0, y: 0, width: 200, height: 100)
        scroll.scrollableAxes = [.horizontal, .vertical]
        let document = View()
        document.frame = Rect(x: 0, y: 0, width: 1_000, height: 1_000)
        scroll.documentView = document
        scroll.layoutIfNeeded()
        return (scroll, document)
    }

    @Test func aViewFloatsOnOneAxisAndScrollsOnTheOther() {
        let (scroll, document) = makeScroll()
        let titles = View()
        titles.frame = Rect(x: 300, y: 0, width: 50, height: 20)
        scroll.addFloatingSubview(titles, for: .vertical)
        scroll.layoutIfNeeded()
        #expect(scroll.hitTest(Point(x: 10, y: 10)) === document)
        scroll.contentOffset = Point(x: 290, y: 500)
        #expect(scroll.hitTest(Point(x: 15, y: 10)) === titles)
        #expect(scroll.hitTest(Point(x: 5, y: 10)) === document)
        #expect(scroll.hitTest(Point(x: 15, y: 30)) === document)
        #expect(
            titles.convert(titles.bounds, to: scroll)
                == Rect(x: 10, y: 0, width: 50, height: 20))
        titles.removeFromSuperview()
        #expect(scroll.hitTest(Point(x: 15, y: 10)) === document)
    }

    @Test func aFloatingViewOverAListTakesThePointer() {
        let list = ListView()
        list.frame = Rect(x: 0, y: 0, width: 200, height: 100)
        list.applySnapshot(try! CollectionSnapshot(ids: Array(0..<50)))
        let badge = View()
        badge.frame = Rect(x: 150, y: 10, width: 20, height: 20)
        list.addFloatingSubview(badge, for: .vertical)
        list.layoutIfNeeded()
        #expect(list.hitTest(Point(x: 160, y: 20)) === badge)
        #expect(list.hitTest(Point(x: 60, y: 20)) === list)
    }

    @Test func aViewTakesThePointerWhereAnEffectShowsIt() {
        let (scroll, _) = makeScroll()
        let root = View()
        root.frame = Rect(x: 0, y: 0, width: 400, height: 400)
        let header = View()
        header.frame = Rect(x: 0, y: 200, width: 100, height: 100)
        root.addSubview(scroll)
        root.addSubview(header)
        header.setScrollEffects(
            [
                ScrollEffect(
                    .translationY,
                    stops: [.init(offset: 0, value: 0), .init(offset: 100, value: 80)]),
                ScrollEffect(
                    .scale, stops: [.init(offset: 0, value: 1), .init(offset: 100, value: 0.5)]),
                ScrollEffect(
                    .opacity, stops: [.init(offset: 0, value: 1), .init(offset: 100, value: 0.2)]),
            ], following: scroll)
        #expect(root.hitTest(Point(x: 5, y: 205)) === header)
        scroll.contentOffset.y = 100
        #expect(root.hitTest(Point(x: 5, y: 205)) === root)
        #expect(root.hitTest(Point(x: 30, y: 350)) === header)
        #expect(
            header.convert(header.bounds, to: root)
                == Rect(x: 25, y: 305, width: 50, height: 50))
        #expect(header.transform == .identity)
        #expect(header.alphaValue == 1)
        header.setScrollEffects([], following: nil)
        #expect(root.hitTest(Point(x: 5, y: 205)) === header)
        #expect(header.propertyLinks.isEmpty)
    }
}
