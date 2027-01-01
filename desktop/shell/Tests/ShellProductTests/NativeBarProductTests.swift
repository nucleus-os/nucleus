import BitmeadowUI
import UITestSupport
import Testing

@testable import ShellProduct

@MainActor
@Suite(.uiContext)
struct NativeBarProductTests {
    @Test func shellWindowDisplayTitleHasDeterministicFallbacks() {
        #expect(ShellWindowSnapshot(id: 1, title: "Editor").displayTitle == "Editor")
        #expect(
            ShellWindowSnapshot(id: 2, applicationID: "org.example.App").displayTitle
                == "org.example.App")
        #expect(ShellWindowSnapshot(id: 3).displayTitle == "Untitled")
    }

    @Test func clockRetainsItsLabelAcrossUpdates() {
        let clock = ClockWidget()
        let label = clock.label
        clock.update(displayText: "9:41 AM")
        #expect(clock.label === label)
        #expect(label.text == "9:41 AM")
        #expect(clock.accessibilityLabel == "Time, 9:41 AM")
    }

    @Test func taskbarPublishesTypedActionsAndIgnoresUnknownWindows() {
        let taskbar = TaskbarWidget()
        taskbar.update(windows: [
            ShellWindowSnapshot(id: 41, title: "Terminal", isActive: true),
            ShellWindowSnapshot(id: 42, applicationID: "org.example.Editor"),
        ])
        var received: [(UInt64, ShellWindowAction)] = []
        taskbar.onWindowAction = { received.append(($0, $1)) }

        taskbar.perform(.activate, forWindow: 42)
        taskbar.perform(.setMinimized(true), forWindow: 41)
        taskbar.perform(.close, forWindow: 999)

        taskbar.update(windows: [
            ShellWindowSnapshot(id: 42, title: "Renamed Editor")
        ])
        taskbar.perform(.close, forWindow: 41)

        #expect(received.count == 2)
        #expect(received[0].0 == 42)
        #expect(received[0].1 == .activate)
        #expect(received[1].0 == 41)
        #expect(received[1].1 == .setMinimized(true))
        #expect(taskbar.windows.map(\.id) == [42])
    }

    @Test func productCompositionOwnsTheNativeBarSections() {
        let product = ShellProductController()
        product.updateWindows([
            ShellWindowSnapshot(id: 7, title: "Browser", isMinimized: true)
        ])
        product.updateClock(displayText: "10:08 PM")
        product.updateBattery(BatteryLevel(fraction: 0.62))

        let first = product.makeBar(forOutput: 1)
        let second = product.makeBar(forOutput: 2)
        #expect(first.barView.widgets(in: .start).first === first.taskbarWidget)
        #expect(first.barView.widgets(in: .center).first === first.clockWidget)
        #expect(first.barView.widgets(in: .end).first === first.batteryWidget)
        #expect(first.barView.backgroundColor == Color(0, 0, 0, 1))
        #expect(first.taskbarWidget.windows.map(\.id) == [7])
        #expect(second.clockWidget.displayText == "10:08 PM")
        #expect(second.batteryWidget.level.fraction == 0.62)

        product.removeBar(forOutput: 1)
        #expect(product.barsByOutput[1] == nil)
        #expect(product.barsByOutput[2] === second)
    }

    /// A window that opens while the bars are on screen has a button on each,
    /// which follows it.
    @Test func aWindowThatOpensLaterHasItsButtonOnEveryBar() throws {
        let product = ShellProductController()
        product.updateClock(displayText: "10:08 PM")
        let bars = [1, 2].map { product.makeBar(forOutput: $0) }
        for bar in bars { bar.barView.frame = Rect(x: 0, y: 0, width: 1024, height: 28) }
        let roots = bars.map { $0.barView as View }
        LayoutScheduler.run(roots: roots)

        for title in ["", "kitty", "workspace-switch"] {
            for isActive in [false, true] {
                product.updateWindows([
                    ShellWindowSnapshot(id: 7, title: title, isActive: isActive)
                ])
                LayoutScheduler.run(roots: roots)
                for bar in bars {
                    let row = try #require(bar.taskbarWidget.subviews.first)
                    let button = try #require(row.subviews.first)
                    let shown = bar.barView.convert(button.bounds, from: button)
                    #expect(shown.size.width >= 64 && shown.size.height == 22, "\(shown)")
                    #expect(shown.origin.x == bar.barView.edgeMargin, "\(shown)")
                    #expect(
                        bar.taskbarWidget.bounds.size.width >= shown.size.width,
                        "\(bar.taskbarWidget.frame) in \(bar.barView.bounds)")
                }
            }
        }
    }

    @Test func productCompositionOwnsCoveringWallpapersPerOutput() {
        let product = ShellProductController()
        let first = product.makeWallpaper(
            forOutput: 1,
            sourcePath: "/wallpapers/first.jpeg")
        let same = product.makeWallpaper(
            forOutput: 1,
            sourcePath: "/wallpapers/first.jpeg")
        let second = product.makeWallpaper(
            forOutput: 2,
            sourcePath: "/wallpapers/second.jpeg")

        #expect(first === same)
        #expect(first.imageView.source == .resource("/wallpapers/first.jpeg"))
        #expect(first.imageView.contentMode == .cover)
        #expect(first.imageView.layerPresentation.role == .wallpaper)
        #expect(!first.imageView.isHitTestingEnabled)
        #expect(product.wallpapersByOutput[2] === second)

        product.removeWallpaper(forOutput: 1)
        #expect(product.wallpapersByOutput[1] == nil)
        #expect(product.wallpapersByOutput[2] === second)
    }
}
