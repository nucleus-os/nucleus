internal import BitmeadowGraphics

/// Ordered interval tree. Each node covers a consecutive range of draws.
/// State commands survive pruning so even a clip outside a save scope
/// still applies to every subsequent survivor. Transforms live on the draws.
struct PaintReplayIndex: Sendable {
    private var bounds: [RenderRect]
    private var state: [Int] = []
    private let base: Int

    init?(_ commands: [PaintCommand], payload: [UInt8]) {
        guard commands.count >= 64 else { return nil }
        var size = 1
        while size < commands.count { size *= 2 }
        base = size
        bounds = Array(repeating: RenderRect(), count: size * 2)
        for (i, command) in commands.enumerated() {
            switch command.kind {
            case .save, .restore, .clipPath:
                state.append(i)
            case .textLayout:
                // Ink can overhang the layout box.
                return nil
            case .rect, .roundedRect, .image, .path:
                guard let coverage = Self.coverage(command, payload) else { return nil }
                bounds[size + i] = coverage
            }
        }
        for i in (1..<size).reversed() {
            let left = bounds[i * 2]
            let right = bounds[i * 2 + 1]
            bounds[i] = left.w == 0 ? right : right.w == 0 ? left : unionRect(left, right)
        }
    }

    @MainActor
    func capture(in storage: SnapshotStorage, into keys: inout SnapshotStorage.Links) {
        storage.buffer(bounds, restoration: true, into: &keys)
        storage.buffer(state, restoration: true, into: &keys)
    }

    func select(_ commands: [PaintCommand], in damage: RenderRect) -> [PaintCommand] {
        var result: [PaintCommand] = []
        var next = 0
        func emitState(before end: Int) {
            while next < state.count && state[next] < end {
                result.append(commands[state[next]])
                next += 1
            }
        }
        func visit(_ node: Int) {
            guard intersectRect(bounds[node], damage) != nil else { return }
            if node < base {
                visit(node * 2)
                visit(node * 2 + 1)
            } else {
                emitState(before: node - base)
                result.append(commands[node - base])
            }
        }
        visit(1)
        emitState(before: commands.count)
        return result
    }

    private static func coverage(_ c: PaintCommand, _ payload: [UInt8]) -> RenderRect? {
        // A pointwise blend needs every earlier draw at the damaged pixels,
        // in order. Filters and runtime shaders may read outside that area.
        guard !c.stroke, c.blurSigma == 0, c.effectHandle == 0 else { return nil }
        var x = c.x, y = c.y, r = c.x + c.w, b = c.y + c.h
        if c.kind == .path {
            guard
                let points = PaintPayload.decode(
                    payload, offset: c.payloadOffset, length: c.payloadLength
                )?.points, !points.isEmpty, points.count.isMultiple(of: 2),
                points.allSatisfy(\.isFinite)
            else { return nil }
            // Bézier curves stay inside the hull of their control points.
            x = points[0]; r = x
            y = points[1]; b = y
            for i in stride(from: 2, to: points.count, by: 2) {
                x = min(x, points[i]); r = max(r, points[i])
                y = min(y, points[i + 1]); b = max(b, points[i + 1])
            }
        }
        guard r > x, b > y else { return nil }
        if let t = c.transform {
            let u = (t.a * x, t.a * r, t.c * y, t.c * b)
            let v = (t.b * x, t.b * r, t.d * y, t.d * b)
            x = min(u.0, u.1) + min(u.2, u.3) + t.tx
            r = max(u.0, u.1) + max(u.2, u.3) + t.tx
            y = min(v.0, v.1) + min(v.2, v.3) + t.ty
            b = max(v.0, v.1) + max(v.2, v.3) + t.ty
        }
        guard x.isFinite, y.isFinite, (r - x).isFinite, (b - y).isFinite,
            r > x, b > y
        else { return nil }
        return RenderRect(x: x, y: y, w: r - x, h: b - y)
    }
}
