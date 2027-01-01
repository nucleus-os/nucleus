@testable import RenderModel
import BitmeadowGeometry
import Testing

@testable import BitmeadowUI

/// A desktop's own motions, drawn from what the UI last published while it is
/// busy for half a second.
@MainActor
@Suite struct PresentedMotionTests {
    /// Views of 40 by 40, told apart by the opacity their model keeps.
    private struct Row {
        let stage: ScrollStage
        let views: [View]

        /// Where each view shows at `time`, nil for one that is gone.
        @MainActor
        func positions(in scene: RenderSnapshot, at time: UInt64, _ axis: KeyPath<Point2D, Float>)
            -> [Float]
        {
            let sample = scene.samplingAnimations(at: ScrollStage.ms(time)) ?? scene
            return sample.tree.layers.values
                .filter { $0.effectiveBounds().w == 40 }
                .sorted { $0.id < $1.id }
                .map { $0.effectivePosition()[keyPath: axis] }
        }
    }

    private func row(_ frames: [Point]) throws -> Row {
        var views: [View] = []
        let stage = try ScrollStage {
            let root = View()
            root.frame = Rect(x: 0, y: 0, width: 600, height: 600)
            for origin in frames {
                let view = View()
                view.frame = Rect(x: origin.x, y: origin.y, width: 40, height: 40)
                view.cornerRadius = 4
                root.addSubview(view)
                views.append(view)
            }
            return root
        }
        return Row(stage: stage, views: views)
    }

    /// Icons make room for one more, the farther ones by as much.
    @Test func dockIconsMakeRoomThroughAStall() throws {
        let row = try row((0..<6).map { Point(x: Double($0) * 50, y: 0) })
        let stage = row.stage
        _ = try stage.frame(at: ScrollStage.ms(0))
        var outcomes: [Int: [AnimationOutcome]] = [:]
        for index in 3..<6 {
            row.views[index].animate(
                .positionX, from: Double(index) * 50, to: Double(index) * 50 + 50,
                timing: .spring()
            ) { outcomes[index, default: []].append($0) }
        }
        let scene = try stage.frame(at: ScrollStage.ms(16))
        let revision = stage.store.revision
        var last = row.positions(in: scene, at: 16, \.x)
        #expect(last.count == 6)
        for time in stride(from: 24 as UInt64, through: 516, by: 8) {
            let now = row.positions(in: scene, at: time, \.x)
            #expect(now[0..<3] == [0, 50, 100])
            // They move as one.
            #expect(abs(now[4] - now[3] - 50) < 0.01 && abs(now[5] - now[4] - 50) < 0.01)
            #expect(abs(now[3] - last[3]) < 12, "a jump at \(time): \(last[3]) to \(now[3])")
            last = now
        }
        #expect(last[3] > 190)
        #expect(stage.store.revision == revision)
        #expect(outcomes.isEmpty, "the UI is busy")
        for time in [3_000, 3_016] as [UInt64] { _ = try stage.frame(at: ScrollStage.ms(time)) }
        #expect(outcomes == [3: [.completed], 4: [.completed], 5: [.completed]])
    }

    /// A dismissed notification fades while the ones below close the gap, and
    /// a new one pushes them back down before they are there.
    @Test func aNotificationLeavesAmongMovingNeighbors() throws {
        let row = try row((0..<3).map { Point(x: 0, y: Double($0) * 50) })
        let stage = row.stage
        _ = try stage.frame(at: ScrollStage.ms(0))
        var outcomes: [String: [AnimationOutcome]] = [:]
        row.views[0].fadeOut(timing: .fast, disposition: .removeFromSuperview) {
            outcomes["fade", default: []].append($0)
        }
        for index in 1...2 {
            row.views[index].animate(
                .positionY, from: Double(index) * 50, to: Double(index) * 50 - 50,
                timing: .spring()
            ) { outcomes["up", default: []].append($0) }
        }
        let leaving = try stage.frame(at: ScrollStage.ms(16))
        let before = row.positions(in: leaving, at: 112, \.y)
        #expect(before.count == 3)
        #expect(before[1] > 0 && before[1] < 50)

        for index in 1...2 {
            row.views[index].animate(
                .positionY, from: Double(index) * 50 - 50, to: Double(index) * 50,
                timing: .spring()
            ) { outcomes["down", default: []].append($0) }
        }
        let arriving = try stage.frame(at: ScrollStage.ms(112))
        let after = Array(row.positions(in: arriving, at: 112, \.y).suffix(2))
        #expect(abs(after[0] - before[1]) < 0.5, "from \(before[1]) to \(after[0])")
        for time in stride(from: 112 as UInt64, through: 612, by: 8) {
            let now = Array(row.positions(in: arriving, at: time, \.y).suffix(2))
            #expect(abs(now[1] - now[0] - 50) < 0.01)
        }
        for time in [3_000, 3_016, 3_032] as [UInt64] {
            _ = try stage.frame(at: ScrollStage.ms(time))
        }
        #expect(row.views[0].superview == nil)
        #expect(outcomes["fade"] == [.completed])
        #expect(outcomes["up"] == [.superseded, .superseded])
        #expect(outcomes["down"] == [.completed, .completed])
    }

    /// A panel sent back while it slides in turns around where it shows, with
    /// the speed it has.
    @Test func anInterruptedPanelTurnsAroundWhereItShows() throws {
        let row = try row([Point(x: -40, y: 0)])
        let stage = row.stage
        _ = try stage.frame(at: ScrollStage.ms(0))
        var outcomes: [String: [AnimationOutcome]] = [:]
        let panel = row.views[0]
        panel.animate(.positionX, from: -40, to: 360, timing: .spring()) {
            outcomes["in", default: []].append($0)
        }
        let opening = try stage.frame(at: ScrollStage.ms(16))
        let shown = [96, 104, 112].map { row.positions(in: opening, at: $0, \.x)[0] }
        #expect(shown[2] > shown[1] && shown[2] < 360)

        panel.animate(.positionX, from: 360, to: -40, timing: .spring()) {
            outcomes["out", default: []].append($0)
        }
        let closing = try stage.frame(at: ScrollStage.ms(112))
        let turned = [112, 114, 612].map { row.positions(in: closing, at: $0, \.x)[0] }
        #expect(abs(turned[0] - shown[2]) < 0.5, "from \(shown[2]) to \(turned[0])")
        #expect(turned[1] > turned[0], "it keeps its speed at first")
        #expect(turned[2] < 0)
        for time in [3_000, 3_016] as [UInt64] { _ = try stage.frame(at: ScrollStage.ms(time)) }
        #expect(outcomes == ["in": [.superseded], "out": [.completed]])
    }
}
