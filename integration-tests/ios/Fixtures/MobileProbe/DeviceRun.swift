#if !targetEnvironment(simulator)
import MutationScenes
import BitmeadowPresentation
import BitmeadowSynchronization
import BitmeadowUI
import UIKit
import UIKitHost

/// One foreground run per launch. Keep formatting and device queries out
/// of the measured interval and preserve incomplete attempts in the trace.
final class DeviceRun: View {
    enum Workload: String {
        case small, scroll, table, idle, sustained, pauses

        static let gaps = [50, 125, 250, 500, 1000, 2000]

        var scrolls: Bool { self == .scroll || self == .sustained }
        var count: Int {
            switch self {
            case .sustained: 7200
            case .scroll: 720
            case .idle: 1
            case .pauses: Self.gaps.count * 2
            default: 250
            }
        }
    }

    static var selected: Workload? {
        guard let value = ProcessInfo.processInfo.environment["MOBILE_WORKLOAD"] else { return nil }
        guard let workload = Workload(rawValue: value) else {
            fatalError("unknown mobile workload")
        }
        return workload
    }

    private let workload: Workload
    private let content: View
    private var request: FrameRequest?
    private var step = 0
    private var startTime: UInt64 = 0
    private var size = Size.zero
    private let history: Lock<WindowFrameHistory>

    init(_ workload: Workload) {
        self.workload = workload
        history = Lock(WindowFrameHistory(capacity: workload.count + 512))
        if workload == .table {
            content = LabelTable(at: 0)
        } else {
            let scroll = workload.scrolls
            content = MutationList(side: 10, count: scroll ? 24 : 4, scrolling: scroll)
        }
        super.init()
        backgroundColor = Color(0.09, 0.10, 0.12, 1)
        addSubview(content)
    }

    override func layout() {
        let w = workload == .table ? 1920.0 : MutationList.extent
        let h = workload == .table ? 1200.0 : MutationList.extent
        let scale = min(1, bounds.width / w, bounds.height / h)
        guard scale > 0 else { return }
        content.frame = Rect(
            x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
        content.transform = .scale(x: scale, y: scale)
    }

    func start(_ connection: UIKitConnection) {
        guard request == nil, step == 0, let screen = connection.windowScene?.screen else {
            fail("interrupted")
        }
        connection.protectsSnapshot = false
        let info = ProcessInfo.processInfo
        print(
            "device \(workload.rawValue) scale=\(screen.scale) max=\(screen.maximumFramesPerSecond) lowPower=\(info.isLowPowerModeEnabled) thermal=\(info.thermalState.rawValue)"
        )
        let windowID = connection.id
        WindowFrameProbe.capture = { [weak self] window, _ in
            guard let self, window == windowID else { return nil }
            let index = UInt64(step)
            let began = startTime
            let published = DispatchTime.now().uptimeNanoseconds
            return WindowFrameProbe { [history] id, event in
                guard id.window == window else { return }
                history.withLock {
                    $0.record(id, event, run: index, effects: [began, published])
                }
            }
        }
        request = requestFrames { [weak self] _ in self?.advance() }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(180))
            self.fail("timeout")
        }
    }

    private func advance() {
        if step == 0 { size = bounds.size }
        guard size == bounds.size else { fail("geometry changed") }
        if step == LabelTable.warm + workload.count {
            request?.cancel()
            request = nil
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(750))
                self.finish()
            }
            return
        }
        if (workload == .idle || workload == .pauses) && step == LabelTable.warm {
            request?.cancel()
            request = nil
            Task { @MainActor in
                let gaps = workload == .idle ? [2000] : Workload.gaps + Workload.gaps.reversed()
                for gap in gaps {
                    try? await Task.sleep(for: .milliseconds(gap))
                    self.edit()
                }
                try? await Task.sleep(for: .seconds(1))
                self.finish()
            }
            return
        }
        edit()
    }

    private func edit() {
        step += 1
        startTime = DispatchTime.now().uptimeNanoseconds
        if let list = content as? MutationList {
            let index = max(0, step - LabelTable.warm - 1)
            if workload.scrolls && step > LabelTable.warm {
                guard list.scroll(step: index) else { fail("scroll range") }
                list.apply(index.isMultiple(of: 30) ? .text : .move)
            } else {
                list.apply(
                    workload == .pauses && step > LabelTable.warm
                        ? .text
                        : [.text, .wrap, .move][
                            step <= LabelTable.warm ? (step - 1) % 3 : index % 3])
            }
        } else if let table = content as? LabelTable {
            table.advance(to: step)
        }
    }

    private func finish() -> Never {
        WindowFrameProbe.capture = nil
        let record = history.withLock { $0 }
        var visible = Set<UInt64>()
        var failed = 0
        print(
            "frames warm=\(LabelTable.warm) steps=\(step) lost=\(record.lostEvents) thermal=\(ProcessInfo.processInfo.thermalState.rawValue)"
        )
        print(
            "step generation serial edit published callback target interval deadline queued received rendering acquireNs submit retired gpuStart gpuEnd feedback shown planNs damageNs paintingNs compositeNs submitNs finalizeNs renderThreadNs reused visited lowered compared candidates drawn damagePixels"
        )
        for s in record.samples.values.sorted(by: { $0.id.serial < $1.id.serial }) {
            let feedback: String
            switch s.feedback {
            case .pending: feedback = "pending"
            case .discarded: feedback = "discarded"
            case .cancelled: feedback = "cancelled"
            case .untimed: feedback = "untimed"
            case .received(let p):
                feedback = p.source == .drawable ? "drawable" : "other"
                if p.source == .drawable, p.time > 0, s.retirement?.success == true,
                    s.end != nil, let index = s.run, index > UInt64(LabelTable.warm)
                {
                    visible.insert(index)
                }
            }
            if s.retirement?.success == false { failed += 1 }
            let fields: [UInt64?] = [
                s.run, s.id.generation, s.id.serial, s.effects[0], s.effects[1],
                s.target?.callbackNanoseconds, s.target?.presentationNanoseconds,
                s.target?.refreshIntervalNanoseconds, s.target?.deadlineNanoseconds,
                s.work?.queued, s.work?.received, s.work?.rendering, s.work?.acquireNs,
                s.end, s.retirement?.time, s.retirement?.composition?.lowerBound,
                s.retirement?.composition?.upperBound,
            ]
            let costs = [
                s.work?.planNs, s.work?.damageNs, s.work?.paintingNs,
                s.work?.compositeNs, s.work?.submitNs, s.work?.finalizeNs,
                s.work?.renderThreadNs, s.work.map { $0.reusedPlan ? 1 : 0 },
                s.work?.visited, s.work?.lowered, s.work?.compared,
                s.work?.candidates, s.work?.drawn, s.work?.damagePixels,
            ]
            print(
                fields.map { String($0 ?? 0) }.joined(separator: " "), feedback, s.shown?.time ?? 0,
                costs.map { String($0 ?? 0) }.joined(separator: " "))
        }
        guard failed == 0, record.lostEvents == 0 else { fail("presentation") }
        if visible.isEmpty,
            record.samples.values.contains(where: { sample in
                guard let index = sample.run, index > UInt64(LabelTable.warm),
                    sample.retirement?.success == true, case .untimed = sample.feedback
                else { return false }
                return true
            })
        {
            print("MobileProbe unconfirmed retired drawable without presentation time")
            exit(2)
        }
        guard !visible.isEmpty else { fail("presentation") }
        print("MobileProbe measured visible=\(visible.count) edits=\(step - LabelTable.warm)")
        exit(0)
    }

    private func fail(_ reason: String) -> Never {
        print("MobileProbe failed \(reason)")
        exit(1)
    }
}
#endif
