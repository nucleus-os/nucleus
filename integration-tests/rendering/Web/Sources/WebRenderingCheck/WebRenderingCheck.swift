import JavaScriptEventLoop
import JavaScriptKit
import Bitmeadow

// Each kind of thing a window composes, in a browser. A frame draws only what
// changed since the one before, so after a change the canvas has to have the
// very pixels that a device with nothing kept draws of the same scene. What it
// has where the arithmetic is simple is checked beside that.

@main
struct WebRenderingCheck: App {
    var body: some Scene {
        WindowGroup("Rendering check") { Stage() }
    }
}

@MainActor
final class Stage: View {
    private var started = false

    override init() {
        super.init()
        backgroundColor = .white
    }

    override func layout() {
        guard !started else { return }
        started = true
        Task { await Checks(stage: self).run() }
    }
}

extension Color {
    fileprivate static let white = Color(1, 1, 1, 1)
    fileprivate static let black = Color(0, 0, 0, 1)
    fileprivate static let red = Color(1, 0, 0, 1)
    fileprivate static let green = Color(0, 1, 0, 1)
    fileprivate static let blue = Color(0, 0, 1, 1)
}

@MainActor
private final class Checks {
    private let stage: View
    private let page = JSObject.global.browserCheck.object!
    private var failures: [String] = []
    private var check = ""

    init(stage: View) { self.stage = stage }

    func run() async {
        await thePageShowsWhereNothingIsDrawn()
        await shapesKeepToTheirOutline()
        await opacityIsInherited()
        await aShadowIsABlurredEdge()
        await aBackdropIsABlurredEdge()
        await glassFollowsWhatItCovers()
        await picturesShow()
        await textChanges()
        await contentScrolls()
        await theWindowFollowsItsCanvas()
        await animationsFinish()
        await nothingNewDrawsNothing()
        everyShaderDrew()
        print("Rendering checks finished with \(failures.count) failures")
        _ = page.finish!(failures.joined(separator: "\n"))
    }

    // MARK: - Checks

    /// The page's color is behind the window, and beneath what is translucent.
    private func thePageShowsWhereNothingIsDrawn() async {
        begin("page")
        stage.backgroundColor = nil
        let square = add(Rect(x: 20, y: 20, width: 60, height: 60), .red)
        let faded = add(Rect(x: 120, y: 20, width: 60, height: 60), .white)
        faded.alphaValue = 0.5
        await settle()
        await expectPixel(10, 10, [16, 16, 20])
        await expectPixel(50, 50, [255, 0, 0])
        await expectPixel(150, 50, [136, 136, 138])
        await expectRepaired("drawn")
        square.frame.origin.x = 220
        await settle()
        await expectPixel(50, 50, [16, 16, 20])
        await expectRepaired("uncovered")
        stage.backgroundColor = .white
    }

    private func shapesKeepToTheirOutline() async {
        begin("shapes")
        let card = add(Rect(x: 20, y: 20, width: 100, height: 60), .red)
        card.cornerRadius = 20
        card.border = Border(width: 4, color: .blue)
        let square = add(Rect(x: 200, y: 20, width: 60, height: 60), .green)
        let framed = add(Rect(x: 20, y: 120, width: 60, height: 60), .green)
        framed.border = Border(width: 3, color: .blue)
        await settle()
        await expectPixel(20, 120, [0, 0, 255])
        await expectPixel(77, 150, [0, 0, 255])
        await expectPixel(76, 150, [0, 255, 0])
        await expectPixel(80, 150, [255, 255, 255])
        await expectPixel(22, 22, [255, 255, 255])
        await expectPixel(70, 21, [0, 0, 255])
        await expectPixel(70, 50, [255, 0, 0])
        await expectPixel(259, 79, [0, 255, 0])
        await expectPixel(260, 80, [255, 255, 255])
        await expectRepaired("drawn")

        square.frame = Rect(x: 90, y: 50.5, width: 60, height: 60)
        await settle()
        await expectPixel(230, 50, [255, 255, 255])
        await expectPixel(100, 60, [0, 255, 0])
        await expectRepaired("moved over another")
    }

    /// A view's opacity is also that of each view inside it.
    private func opacityIsInherited() async {
        begin("opacity")
        let group = add(Rect(x: 20, y: 20, width: 160, height: 100), nil)
        let below = add(Rect(x: 0, y: 0, width: 100, height: 100), .red, in: group)
        add(Rect(x: 50, y: 0, width: 100, height: 100), .green, in: group)
        group.alphaValue = 0.5
        await settle()
        await expectPixel(30, 60, [255, 128, 128])
        await expectPixel(90, 60, [128, 191, 64])
        await expectRepaired("faded")

        below.backgroundColor = .blue
        await settle()
        await expectPixel(30, 60, [128, 128, 255])
        await expectPixel(90, 60, [64, 191, 128])
        await expectRepaired("changed inside")
    }

    private func aShadowIsABlurredEdge() async {
        begin("shadow")
        // Its lower edge is at 140, blurred by ten points.
        let card = add(Rect(x: 100, y: 20, width: 200, height: 60), .red)
        card.shadow = Shadow(offsetX: 0, offsetY: 60, blurRadius: 20, opacity: 1, color: .black)
        await settle()
        await expectEdge { (200, 140 + $0) }
        await expectRepaired("cast")

        card.frame.origin.x = 130
        await settle()
        await expectEdge { (230, 140 + $0) }
        await expectRepaired("moved")
    }

    /// Straight edges blurred by a Gaussian, whatever steps it is drawn in.
    private func aBackdropIsABlurredEdge() async {
        begin("backdrop")
        let dark = add(Rect(x: 0, y: 0, width: 200, height: 400), .black)
        let backdrop = stage.uiContext.construct { BackdropView(effect: .gaussianBlur(sigma: 10)) }
        backdrop.frame = Rect(x: 40, y: 20, width: 320, height: 300)
        stage.addSubview(backdrop)
        await settle()
        await expectEdge { (200 + $0, 170) }
        await expectPixel(199, 10, [0, 0, 0])
        await expectPixel(200, 10, [255, 255, 255])
        await expectRepaired("small")

        backdrop.effect = .gaussianBlur(sigma: 40)
        await settle()
        await expectEdge(scale: 4) { (200 + $0, 170) }
        await expectRepaired("large")

        dark.frame.size.width = 180
        await settle()
        await expectEdge(scale: 4) { (180 + $0, 170) }
        await expectRepaired("over what changed")
        dark.frame = .zero
    }

    private func glassFollowsWhatItCovers() async {
        begin("glass")
        let stripes = add(Rect(x: 0, y: 0, width: 400, height: 300), nil)
        for index in 0..<25 {
            add(
                Rect(x: Double(index) * 16, y: 0, width: 8, height: 300),
                index.isMultiple(of: 5) ? .red : .black, in: stripes)
        }
        let glass = stage.uiContext.construct {
            VisualEffectView(material: .sidebar, blendingMode: .withinWindow, state: .active)
        }
        glass.frame = Rect(x: 60, y: 40, width: 240, height: 160)
        glass.cornerRadius = 16
        glass.shadow = Shadow(
            offsetX: 0, offsetY: 8, blurRadius: 24, cornerRadius: 16, opacity: 0.4, color: .black)
        stage.addSubview(glass)
        let label = stage.uiContext.construct { Label("Glass") }
        label.frame = Rect(x: 20, y: 20, width: 120, height: 24)
        glass.addSubview(label)
        await settle()
        let (dark, light) = (await pixel(164, 150), await pixel(172, 150))
        expect(
            zip(dark, light).allSatisfy { abs($0 - $1) < 24 },
            "stripes show through: \(dark) beside \(light)")
        await expectRepaired("drawn")

        label.text = "Something else"
        await settle()
        await expectRepaired("text above it")

        add(Rect(x: 150, y: 100, width: 60, height: 60), .green, in: stripes)
        await settle()
        await expectRepaired("content below it")

        for step in 1...4 {
            glass.frame.origin = Point(x: 60 + Double(step) * 13, y: 40 + Double(step) * 5.5)
            await nextFrame()
        }
        await settle()
        await expectRepaired("moved")

        // Over glass that keeps still.
        let above = add(Rect(x: 80, y: 90, width: 90, height: 90), .blue)
        for step in 1...4 {
            above.frame.origin.x = 80 + Double(step) * 17
            await nextFrame()
        }
        await settle()
        await expectRepaired("beneath what moves")

        glass.alphaValue = 0.5
        await settle()
        await expectRepaired("faded")
    }

    private func picturesShow() async {
        begin("pictures")
        // Red, then half of blue, 256 pixels square.
        let picture = ImageRequestSource.resource(
            "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAQAAAAEAAQMAAABmvDolAAAABlBMVEX/AAAAAP9s"
                + "of2OAAAAAnRSTlP/gAgPs2oAAAA0SURBVHja7cqhAQAADAIg/396615ggExSrkQQBEEQBEEQBEEQBEEQBE"
                + "EQBEEQBEEQBGE7PAL48OL9NCfdAAAAAElFTkSuQmCC")
        let view = stage.uiContext.construct { ImageView() }
        view.frame = Rect(x: 20, y: 20, width: 300, height: 150)
        view.source = picture
        stage.addSubview(view)
        for _ in 0..<100 where view.loadState != .loaded { await sleep(20) }
        expect(view.loadState == .loaded, "the picture is \(view.loadState)")
        await settle()
        await expectPixel(60, 100, [255, 0, 0])
        await expectPixel(260, 100, [127, 127, 255])
        await expectRepaired("enlarged")

        view.frame = Rect(x: 20, y: 20, width: 40, height: 40)
        await settle()
        await expectPixel(30, 40, [255, 0, 0])
        await expectPixel(50, 40, [127, 127, 255])
        await expectPixel(100, 40, [255, 255, 255])
        await expectRepaired("shrunk")

        view.frame = Rect(x: 20, y: 20, width: 200, height: 200)
        view.blurRadius = 24
        await settle()
        await expectRepaired("blurred")
    }

    private func textChanges() async {
        begin("text")
        let labels = (0..<40).map { index in
            let label = stage.uiContext.construct { Label("Row \(index)") }
            label.frame = Rect(
                x: 20 + Double(index / 10) * 110, y: 20 + Double(index % 10) * 26,
                width: 100, height: 22)
            stage.addSubview(label)
            return label
        }
        await settle()
        await expectRepaired("drawn")
        for turn in 0..<6 {
            for index in stride(from: turn, to: labels.count, by: 7) {
                labels[index].text = "Turn \(turn * index)"
            }
            await nextFrame()
        }
        await settle()
        await expectRepaired("changed")
    }

    private func contentScrolls() async {
        begin("scrolling")
        let scroll = stage.uiContext.construct { ScrollView() }
        scroll.frame = Rect(x: 20, y: 20, width: 300, height: 200)
        scroll.indicatorVisibilityPolicy = .never
        let document = stage.uiContext.construct { View() }
        document.frame = Rect(x: 0, y: 0, width: 300, height: 1600)
        for index in 0..<40 {
            let row = add(
                Rect(x: 0, y: Double(index) * 40, width: 300, height: 38),
                index.isMultiple(of: 2) ? .green : .red, in: document)
            let label = stage.uiContext.construct { Label("Row \(index)") }
            label.frame = Rect(x: 8, y: 8, width: 200, height: 22)
            row.addSubview(label)
        }
        scroll.documentView = document
        stage.addSubview(scroll)
        await settle()
        await expectPixel(300, 40, [0, 255, 0])
        await expectPixel(300, 221, [255, 255, 255])
        for step in 1...8 {
            scroll.contentOffset = Point(x: 0, y: Double(step) * 20)
            await nextFrame()
        }
        await settle()
        await expectPixel(300, 40, [0, 255, 0])
        scroll.contentOffset = Point(x: 0, y: 200)
        await settle()
        await expectPixel(300, 40, [255, 0, 0])
        await expectRepaired("scrolled")
    }

    private func theWindowFollowsItsCanvas() async {
        begin("resizing")
        add(Rect(x: 0, y: 0, width: 60, height: 60), .red)
        add(Rect(x: 340, y: 200, width: 60, height: 60), .blue)
        await settle()
        let whole = await keep()
        _ = page.resize!(400, 260)
        await settle()
        expect(stage.frame.size == Size(width: 400, height: 260), "the window is \(stage.frame)")
        await expectPixel(30, 30, [255, 0, 0])
        await expectPixel(399, 259, [0, 0, 255])
        await expectRepaired("smaller")
        _ = page.resize!()
        await settle()
        expectSame(whole, await keep(), "back at its size")
    }

    private func animationsFinish() async {
        begin("animation")
        let square = add(Rect(x: 20, y: 20, width: 60, height: 60), .red)
        await settle()
        var outcome: AnimationOutcome?
        square.animate(.opacity, from: 1, to: 0.5, timing: .fast) { outcome = $0 }
        await settle()
        expect(outcome == .completed, "ended as \(String(describing: outcome))")
        await expectPixel(50, 50, [255, 128, 128])
        await expectRepaired("ended")
    }

    private func nothingNewDrawsNothing() async {
        begin("nothing new")
        let square = add(Rect(x: 20, y: 20, width: 60, height: 60), .red)
        await settle()
        let drawn = frames
        square.frame.origin.x = 30
        square.frame.origin.x = 20
        stage.setNeedsLayout()
        await settle()
        expect(frames == drawn, "the canvas was asked for \(frames - drawn) textures")
        await expectPixel(50, 50, [255, 0, 0])
    }

    /// One that no scene here draws with would otherwise pass unseen. The check
    /// of GPU views has the one that shrinks what they show. No view asks for
    /// the one that borders a layer, which the browser compiles all the same.
    private func everyShaderDrew() {
        begin("shaders")
        let drew = page.shaders!().object!
        let names = (0..<Int(drew.length.number!)).map { drew[$0].string! }
        for name in [
            "quadFragment", "shapeFragment", "shadowFragment", "descendFragment",
            "ascendFragment", "glassFragment", "halveFragment", "gaussianFragment",
            "enlargeFragment",
        ] where !names.contains(name) {
            expect(false, "\(name) never drew")
        }
    }

    // MARK: - Support

    private func begin(_ name: String) {
        check = name
        for view in stage.subviews { view.removeFromSuperview() }
    }

    @discardableResult
    private func add(_ frame: Rect, _ color: Color?, in parent: View? = nil) -> View {
        let view = stage.uiContext.construct { View() }
        view.frame = frame
        view.backgroundColor = color
        (parent ?? stage).addSubview(view)
        return view
    }

    private var frames: Int { Int(page.frames!().number ?? 0) }

    /// Until the page draws no more frames.
    private func settle() async {
        var quiet = 0
        var drawn = -1
        for _ in 0..<400 {
            await sleep(16)
            quiet = frames == drawn ? quiet + 1 : 0
            drawn = frames
            if quiet == 6 { return }
        }
        expect(false, "never came to rest")
    }

    private func nextFrame() async {
        let drawn = frames
        for _ in 0..<100 where frames == drawn { await sleep(4) }
    }

    private func sleep(_ milliseconds: Double) async {
        _ = try? await JSPromise(page.sleep!(milliseconds).object!)!.value()
    }

    private func expect(_ condition: Bool, _ message: String) {
        if !condition { failures.append("\(check): \(message)") }
    }

    /// Have another device draw the scene from nothing, and compare.
    private func expectRepaired(_ state: String) async {
        let repaired = await keep()
        let drawn = frames
        _ = page.loseDevice!()
        for _ in 0..<400 where frames == drawn { await sleep(16) }
        expect(frames > drawn, "\(state): nothing drawn on another device")
        await settle()
        expectSame(repaired, await keep(), state)
    }

    private func keep() async -> Double {
        let kept = try? await JSPromise(page.keep!().object!)!.value()
        return kept?.number ?? -1
    }

    /// Where a color comes out halfway between two levels, how the areas drawn
    /// were cut decides which it takes, so a few pixels may be a level apart.
    private func expectSame(_ first: Double, _ second: Double, _ state: String) {
        let difference = page.difference!(first, second)
        let (pixels, most) = (difference.pixels.number ?? .infinity, difference.most.number ?? 0)
        expect(
            pixels == 0 || (most <= 1 && pixels <= 8),
            "\(state): \(difference.summary.string ?? "no frames")")
    }

    private func pixel(_ x: Double, _ y: Double) async -> [Int] {
        guard let promise = page.pixel!(x, y).object.flatMap({ JSPromise($0) }),
            let pixel = try? await promise.value()
        else { return [-1, -1, -1] }
        return (0..<3).map { Int(pixel[$0].number ?? -1) }
    }

    private func expectPixel(_ x: Double, _ y: Double, _ expected: [Int], within: Int = 1) async {
        let actual = await pixel(x, y)
        expect(
            zip(actual, expected).allSatisfy { abs($0 - $1) <= within },
            "(\(x), \(y)) is \(actual), not \(expected)")
    }

    /// From black to white across an edge at 0 that a Gaussian of ten points,
    /// times `scale`, blurs. `place` is where on the canvas a distance from the
    /// edge is.
    private func expectEdge(
        scale: Double = 1, _ place: (Double) -> (x: Double, y: Double)
    ) async {
        // The integral of the Gaussian at the middle of the pixels there.
        let integral =
            scale == 1
            ? [(-10.0, 0.1711), (0, 0.5199), (10, 0.8531), (19, 0.9744)]
            : [(-40.0, 0.1617), (0, 0.5050), (40, 0.8443), (60, 0.9348)]
        for (distance, share) in integral {
            let (x, y) = place(distance)
            let value = Int((share * 255).rounded())
            await expectPixel(x, y, [value, value, value], within: 3)
        }
    }
}
