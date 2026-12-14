internal import NucleusFramePlanning
internal import NucleusCompositorServer
import NucleusCompositorServerTypes
internal import NucleusRenderModel
internal import NucleusRenderer

/// Compare the union of one surface's views in logical square pixels.
/// Keep the previous clock through small changes around the boundary.
struct PacingOutput: Equatable {
    let id: UInt64
    let area: Double
    let refreshNs: UInt64

    static func choose(_ outputs: [Self], previous: UInt64?) -> UInt64? {
        guard
            let best = outputs.filter({ $0.area > 0 }).max(by: {
                if $0.area != $1.area { return $0.area < $1.area }
                if $0.refreshNs != $1.refreshNs { return $0.refreshNs > $1.refreshNs }
                return $0.id > $1.id
            })
        else { return nil }
        if let current = outputs.first(where: { $0.id == previous }),
            current.area * 3 >= best.area * 2
        {
            return current.id
        }
        return best.id
    }

    static func area(of views: [FrameContribution], scale: Double) -> Double {
        var visible = Region()
        for view in views { visible.formUnion(view.visible) }
        return visible.rectangles.reduce(0.0) {
            $0 + Double($1.width) * Double($1.height)
        } / (scale * scale)
    }
}

struct CallbackOpportunity {
    let output: UInt64
    let deadline: UInt64
    let count: Int
}

extension WlCompositor {
    /// All candidates use the same latched revision, before individual
    /// clocks advance their animations. A single visible output needs no
    /// extra planning. Never compare areas from unrelated submissions.
    func choosePacingOutputs(tree: LayerTree, lock: [UInt64: Set<UInt32>]?) {
        guard let feeder else { return }
        let displays = model.server.layout.displays.filter { !$0.clock.suspended }
        let timing = surfacesWithTimingDemand()
        guard !timing.isEmpty else { return }
        let roots = Dictionary(
            uniqueKeysWithValues: displays.map {
                ($0.id, feeder.shownRootSurfaceIDs(outputID: $0.id))
            })
        var coverage: [UInt64: [UInt64: [FrameContribution]]] = [:]
        for surface in timing {
            let state = surface.presentation
            let root = rootSurface(of: surface)
            let visible = displays.filter { roots[$0.id]?.contains(root.objectId) == true }
            var selected = visible.first?.id
            if visible.count > 1 {
                var candidates: [PacingOutput] = []
                for display in visible {
                    let id = display.id
                    if coverage[id] == nil {
                        let rect = display.logicalRect
                        let size = display.pixelSize
                        let contexts = lock.map { Set(($0[id] ?? []).map { ContextID(raw: $0) }) }
                        let views = FrameSampling.contributions(
                            tree: tree, outputID: id,
                            logicalRect: .init(
                                x: rect.x, y: rect.y, width: rect.width, height: rect.height),
                            pixelSize: .init(width: size.width, height: size.height),
                            fractionalScale: display.fractionalScale, lockContexts: contexts)
                        coverage[id] = Dictionary(grouping: views, by: \.clientSurfaceID)
                    }
                    let views = coverage[id]?[UInt64(surface.renderClientSurfaceID)] ?? []
                    let area = PacingOutput.area(of: views, scale: display.fractionalScale)
                    candidates.append(
                        PacingOutput(id: id, area: area, refreshNs: display.clock.refreshNs))
                }
                // A shown descendant with no new sample still gets
                // callbacks on a stable clock of its visible tree.
                selected =
                    PacingOutput.choose(candidates, previous: state.pacingOutput)
                    ?? visible.first { $0.id == state.pacingOutput }?.id
                    ?? visible.map(\.id).min()
            }
            if selected != state.pacingOutput {
                estimates[surface.id] = nil
                state.selectOutput(selected)
                if state.wantsCallback, let chosen = visible.first(where: { $0.id == selected }),
                    chosen.clock.composing == nil
                {
                    chosen.requestRedraw(.frameCallback)
                }
            }
        }
    }

    func estimateCallbacks(outputID: UInt64, targetNs: UInt64) {
        guard let display = model.server.layout.display(id: outputID), !display.clock.suspended,
            let feeder
        else { return }
        let shown = shownSurfaceIDs(rootSurfaceIDs: feeder.shownRootSurfaceIDs(outputID: outputID))
        for id in shown {
            guard let state = surface(id: id.rawValue)?.presentation,
                state.wantsCallback, state.pacingOutput == outputID
            else { continue }
            let earliest = state.lastCallbackNs.map { $0 &+ display.clock.refreshNs } ?? 0
            let deadline = max(earliest, targetNs)
            estimates[id] = CallbackOpportunity(
                output: outputID, deadline: min(estimates[id]?.deadline ?? deadline, deadline),
                count: state.pendingCount)
        }
    }

    func cancelEstimates(outputID: UInt64) {
        estimates = estimates.filter { $0.value.output != outputID }
    }

    func nextCallbackNs(outputs: Set<UInt64>?) -> UInt64? {
        estimates.values.lazy.filter { outputs?.contains($0.output) ?? true }.map(\.deadline).min()
    }

    func serviceCallbacks(nowNs: UInt64, outputs: Set<UInt64>?) {
        guard !estimates.isEmpty, let feeder else { return }
        var shown: [UInt64: Set<WlSurfaceID>] = [:]
        for (id, tick) in estimates
        where tick.deadline <= nowNs && (outputs?.contains(tick.output) ?? true) {
            estimates[id] = nil
            guard let display = model.server.layout.display(id: tick.output),
                !display.clock.suspended, let surface = surface(id: id.rawValue),
                surface.presentation.pacingOutput == tick.output
            else { continue }
            if shown[tick.output] == nil {
                shown[tick.output] = shownSurfaceIDs(
                    rootSurfaceIDs: feeder.shownRootSurfaceIDs(outputID: tick.output))
            }
            guard shown[tick.output]?.contains(id) == true else { continue }
            surface.presentation.completeEstimated(count: tick.count, timestampNs: nowNs)
            if surface.presentation.wantsCallback { requestFrames(showing: surface) }
        }
    }
}
