import JavaScriptEventLoop
import JavaScriptKit
import Bitmeadow
internal import BitmeadowGPUView

// `GPUViewChecks` for a browser, whose SDK has neither Swift Testing nor
// Foundation, and whose frames only the page can run.

@main
struct WebGPUViewCheck: App {
    var body: some Scene {
        WindowGroup("GPU view check") { CheckView() }
    }
}

@MainActor
final class CheckView: View {
    private var started = false

    override init() {
        super.init()
        backgroundColor = Color(0, 0, 1, 1)
    }

    override func layout() {
        guard !started else { return }
        started = true
        Task { await Checks(root: self).run() }
    }
}

@MainActor
private final class Checks {
    private let root: View
    private let page = JSObject.global.browserCheck.object!
    private var failures: [String] = []
    private var check = ""

    init(root: View) { self.root = root }

    func run() async {
        await drawsOnceFollowsItsSizeAndRests()
        await shownSmallerThanItDrew()
        await animationEndsOnItsLastFrame()
        await framesBindAnyNumberOfTimes()
        await softEdgesBlendAsTheWindowDoes()
        await busyGPUNeverHoldsUpThePage()
        await refusedShadersFailOncePerAttempt()
        await compiledShadersDraw()
        await hiddenAndRemovedViewsRest()
        await drawsAgainAfterTheDeviceIsLost()
        print("GPU view checks finished with \(failures.count) failures")
        _ = page.finish!(failures.joined(separator: "\n"))
    }

    // MARK: - Checks

    private func drawsOnceFollowsItsSizeAndRests() async {
        let test = begin("size and rest")
        await settle(test)
        expect(test.submitted == [.red], "drew \(test.submitted.count) times")
        await expectPixel(20, 20, [255, 0, 0, 255])
        await expectPixel(68, 68, [255, 0, 0, 255])
        await expectPixel(80, 80, [0, 0, 255, 255])

        test.supply = { _ in GPUViewUpdate(.green, continues: false) }
        test.view.frame = Rect(x: 10, y: 10, width: 30, height: 40)
        await settle(test)
        expect(test.submitted == [.red, .green], "drew \(test.submitted.count) times")
        await expectPixel(20, 20, [0, 255, 0, 255])
        await expectPixel(50, 20, [0, 0, 255, 255])

        root.setNeedsLayout()
        await settle(test)
        expect(test.submitted.count == 2, "layout at the same size draws nothing")
        end(test)
    }

    /// The window reads what a view drew at another size.
    private func shownSmallerThanItDrew() async {
        let test = begin("shown smaller")
        await settle(test)
        var shrunk = Transform.identity
        (shrunk.m00, shrunk.m11) = (0.25, 0.25)
        test.view.transform = shrunk
        await settle(test)
        // Around the middle of its frame, or from its corner.
        let (middle, corner) = (await pixel(40, 40), await pixel(14, 14))
        expect(
            middle == [255, 0, 0, 255] || corner == [255, 0, 0, 255],
            "shows \(middle) and \(corner)")
        await expectPixel(66, 66, [0, 0, 255, 255])
        let drew = page.shaders!().object!
        expect(
            (0..<Int(drew.length.number!)).contains { drew[$0].string == "shrunkFragment" },
            "was not averaged")
        end(test)
    }

    private func animationEndsOnItsLastFrame() async {
        let test = begin("animation")
        test.supply = { GPUViewUpdate($0 < 12 ? .red : .white, continues: $0 < 12) }
        await settle(test)
        expect(test.submitted.last == .white, "ended on another frame")
        expect(test.opportunities == 12, "\(test.opportunities) opportunities")
        await expectPixel(20, 20, [255, 255, 255, 255])
        end(test)
    }

    private func framesBindAnyNumberOfTimes() async {
        let test = begin("many bindings")
        let content = FillRenderer.Content(color: SIMD4(0, 1, 0, 1), covered: 300)
        test.supply = { GPUViewUpdate(content, continues: $0 < 12) }
        await settle(test)
        await expectPixel(20, 20, [0, 255, 0, 255])
        end(test)
    }

    private func softEdgesBlendAsTheWindowDoes() async {
        for coverage: Float in [0.25, 0.5, 0.75] {
            let test = begin("soft edge \(coverage)")
            // Encodes to 1, 0.5 and 0.
            let color = SIMD4<Float>(1, 0.2140411, 0, coverage)
            test.supply = { _ in
                GPUViewUpdate(FillRenderer.Content(color: color), continues: false)
            }
            await settle(test)
            await expectPixel(
                20, 20,
                [coverage, 0.5 * coverage, 1 - coverage, 1].map { Int(($0 * 255).rounded()) })
            end(test)
        }
    }

    /// Each frame takes the GPU long. The page's event loop keeps running.
    private func busyGPUNeverHoldsUpThePage() async {
        let test = begin("busy GPU")
        await settle(test)
        let stop = page.watch!().function!
        test.supply = { count in GPUViewUpdate(.busy, continues: count < 12) }
        test.view.setNeedsDraw()
        await settle(test)
        let advances = stop().number ?? 0
        expect(advances > 1, "no independent document turns between GPU frames")
        expect(test.submitted.last == .busy, "the last frame never drew")
        await expectPixel(20, 20, [255, 255, 255, 255])
        end(test)
    }

    private func refusedShadersFailOncePerAttempt() async {
        let test = begin(
            "refused shaders",
            shaders: GPUViewShaders(modules: ["fillVertex": "not WGSL", "fillFragment": ""]))
        await settle(test)
        expect(test.failures == 1, "\(test.failures) failures")
        test.view.setNeedsDraw()
        await settle(test)
        expect(test.failures == 1, "a failed view does not try again by itself")
        test.view.retry()
        await settle(test)
        expect(test.failures == 2, "\(test.failures) failures after a retry")
        expect(test.submitted.isEmpty, "drew without shaders")
        end(test)

        let missing = begin("missing shaders", shaders: GPUViewShaders(entries: ["absent"]))
        await settle(missing)
        expect(missing.failures == 1, "\(missing.failures) failures")
        end(missing)
    }

    /// The build compiled this application's own Slang files.
    private func compiledShadersDraw() async {
        let test = begin(
            "compiled shaders",
            shaders: GPUViewShaders(
                entries: ["fillVertex", "fillFragment"],
                uniformBuffers: [0: MemoryLayout<FillRenderer.Uniforms>.size]))
        await settle(test)
        await expectPixel(20, 20, [255, 0, 0, 255])
        end(test)
    }

    private func hiddenAndRemovedViewsRest() async {
        let test = begin("hidden")
        test.supply = { _ in GPUViewUpdate(.green, continues: true) }
        await sleep(200)
        test.view.isHidden = true
        await sleep(100)
        await expectPixel(20, 20, [0, 0, 255, 255])
        let hidden = test.opportunities
        await sleep(200)
        expect(test.opportunities == hidden, "a hidden view kept asking for frames")

        test.supply = { _ in GPUViewUpdate(.red, continues: false) }
        test.view.isHidden = false
        await settle(test)
        await expectPixel(20, 20, [255, 0, 0, 255])
        test.view.removeFromSuperview()
        await sleep(100)
        await expectPixel(20, 20, [0, 0, 255, 255])
        root.addSubview(test.view)
        await settle(test)
        await expectPixel(20, 20, [255, 0, 0, 255])
        end(test)
    }

    private func drawsAgainAfterTheDeviceIsLost() async {
        let test = begin("lost device")
        await settle(test)
        for round in 1...2 {
            let drawn = test.submitted.count
            let prepared = test.prepared
            _ = page.loseDevice!()
            for _ in 0..<100 where test.submitted.count == drawn { await sleep(50) }
            await settle(test)
            expect(test.prepared == prepared + 1, "round \(round): prepared \(test.prepared) times")
            expect(test.submitted.count == drawn + 1, "round \(round): no new frame")
            expect(test.failures == 0, "round \(round): failed")
            await expectPixel(20, 20, [255, 0, 0, 255])
        }
        end(test)
    }

    // MARK: - Support

    private func begin(_ name: String, shaders: GPUViewShaders = FillRenderer.shaders) -> ViewTest {
        check = name
        print("Checking GPUView \(name)")
        let test = root.uiContext.construct { ViewTest(shaders: shaders) }
        test.view.frame = Rect(x: 10, y: 10, width: 60, height: 60)
        root.addSubview(test.view)
        return test
    }

    private func end(_ test: ViewTest) { test.view.removeFromSuperview() }

    /// Until the view has its device and the page draws no more frames.
    private func settle(_ test: ViewTest) async {
        var quiet = 0
        var frames = -1.0
        for _ in 0..<400 {
            await sleep(25)
            let drawn = page.frames!().number ?? 0
            switch test.view.state {
            case .ready, .failed: quiet = drawn == frames ? quiet + 1 : 0
            case .waiting, .preparing: quiet = 0
            }
            frames = drawn
            if quiet == 6 { return }
        }
        expect(false, "never came to rest: \(test.view.state)")
    }

    private func sleep(_ milliseconds: Double) async {
        _ = try? await JSPromise(page.sleep!(milliseconds).object!)!.value()
    }

    private func expect(_ condition: Bool, _ message: String) {
        if !condition { failures.append("\(check): \(message)") }
    }

    private func pixel(_ x: Double, _ y: Double) async -> [Int] {
        guard let promise = page.pixel!(x, y).object.flatMap({ JSPromise($0) }),
            let pixel = try? await promise.value()
        else { return [-9, -9, -9, -9] }
        return (0..<4).map { Int(pixel[$0].number ?? -9) }
    }

    private func expectPixel(_ x: Double, _ y: Double, _ expected: [Int]) async {
        let actual = await pixel(x, y)
        expect(
            zip(actual, expected).allSatisfy { abs($0 - $1) <= 2 },
            "(\(x), \(y)) is \(actual), not \(expected)")
    }
}

extension FillRenderer.Content {
    /// Longer on the GPU than a display frame, and far from its watchdog.
    fileprivate static let busy = Self(color: white.color, work: 100_000)
}

@MainActor
private final class ViewTest {
    let view: GPUView<FillRenderer>
    var supply: (Int) -> GPUViewUpdate<FillRenderer.Content>? = { _ in
        GPUViewUpdate(.red, continues: false)
    }
    private(set) var submitted: [FillRenderer.Content] = []
    private(set) var opportunities = 0
    private(set) var failures = 0
    private(set) var prepared = 0

    init(shaders: GPUViewShaders) {
        view = GPUView(shaders: shaders) { try FillRenderer(device: &$0) }
        view.didSubmit = { [weak self] in self?.submitted.append($0) }
        view.stateDidChange = { [weak self] in
            switch $0 {
            case .ready: self?.prepared += 1
            case .failed(let error):
                self?.failures += 1
                print("GPU view failed: \(error)")
            case .waiting, .preparing: break
            }
        }
        view.update = { [weak self] _ in
            guard let self else { return nil }
            opportunities += 1
            return supply(opportunities)
        }
    }
}
