internal import NucleusGraphics

/// What a renderer cannot draw where it is shown, among other operations. A
/// drawing with any of it keeps a texture.
package struct DrawnApart: Sendable, Equatable {
    package var text: Bool
    /// Pictures, by their handles.
    package var pictures: Set<UInt64>

    package init(text: Bool = false, pictures: Set<UInt64> = []) {
        self.text = text
        self.pictures = pictures
    }
}

/// How a drawing behaves when its commands are drawn where it is shown,
/// instead of into a texture of its own.
///
/// Such a drawing needs no storage, and its commands join those of the views
/// around it in one batch. Only the drawing decides whether it qualifies:
/// neither moving nor scaling it changes how it is drawn.
package struct DirectPainting: Sendable, Equatable {
    /// Commands beyond this many cost more to record again in every frame
    /// than a texture costs to keep.
    package static let maximumCommands = 32
    /// The text, in square points, that a drawing may lay out: a few hundred
    /// glyphs.
    package static let maximumTextArea: Float = 65_536

    /// Whether every command stays inside the drawing's own bounds. Any other
    /// drawing is clipped to them, as a texture of that size would be.
    package let staysInside: Bool
    /// Whether the commands can be faded, or cut by an antialiased edge, one
    /// at a time. Where one covers another, that would let the lower show
    /// through, and the drawing must be composed on its own first.
    package let fadesByCommand: Bool
    /// Whether any command draws text, which not every renderer can do among
    /// other operations.
    package let hasText: Bool

    /// Nil where the drawing keeps a texture: it has too many commands, state
    /// between them, or one that reads its backdrop or costs more to draw than
    /// to sample. So does one with a shape that is rarely asked for: with
    /// jagged edges, the thinnest line there is, or corners cut off.
    init?(_ commands: [PaintCommand], width: Float, height: Float) {
        guard width > 0, height > 0, commands.count <= Self.maximumCommands else { return nil }
        var areas: [RenderRect] = []
        var textArea: Float = 0
        var staysInside = true
        var saved = 0
        for command in commands {
            // Without a clip between them, these change nothing: each draw
            // carries its own transform. Left unbalanced, they would reach the
            // views around the drawing.
            if command.kind == .save { saved += 1; continue }
            if command.kind == .restore {
                saved -= 1
                guard saved >= 0 else { return nil }
                continue
            }
            guard command.blend == .srcOver, command.shading == .color,
                command.blurSigma == 0, command.saturation == 1
            else { return nil }
            switch command.kind {
            case .rect, .roundedRect:
                guard command.antialias else { return nil }
                guard command.stroke else { break }
                let isSquare = command.kind == .rect || command.radius <= 0
                guard command.strokeWidth > 0, !isSquare || command.strokeJoin != .bevel
                else { return nil }
            case .image: guard command.antialias else { return nil }
            case .textLayout:
                // Letters that join, as in Arabic, cover one another. A
                // translucent layout is composed on its own.
                guard command.color.a >= 1 else { return nil }
                textArea += command.w * command.h
                staysInside = false
            case .path, .clipPath, .save, .restore: return nil
            }
            guard let area = Self.area(command) else { return nil }
            if area.x < 0 || area.y < 0 || area.x + area.w > width || area.y + area.h > height {
                staysInside = false
            }
            areas.append(area)
        }
        guard saved == 0, textArea <= Self.maximumTextArea else { return nil }
        self.staysInside = staysInside
        // Text fades as a whole, and its ink can leave its box.
        hasText = commands.contains { $0.kind == .textLayout }
        fadesByCommand = !hasText && !Self.overlap(areas)
    }

    /// The pixels `command` can touch, in the drawing's points; nil where it
    /// draws nothing sensible.
    private static func area(_ command: PaintCommand) -> RenderRect? {
        let outset = command.stroke ? max(command.strokeWidth, 0) / 2 : 0
        let local = RenderRect(
            x: command.x - outset, y: command.y - outset, w: command.w + 2 * outset,
            h: command.h + 2 * outset)
        guard local.w >= 0, local.h >= 0 else { return nil }
        guard let t = command.transform else { return local.isFinite ? local : nil }
        let xs = (t.a * local.x, t.a * (local.x + local.w))
        let xt = (t.c * local.y, t.c * (local.y + local.h))
        let ys = (t.b * local.x, t.b * (local.x + local.w))
        let yt = (t.d * local.y, t.d * (local.y + local.h))
        let left = min(xs.0, xs.1) + min(xt.0, xt.1) + t.tx
        let right = max(xs.0, xs.1) + max(xt.0, xt.1) + t.tx
        let top = min(ys.0, ys.1) + min(yt.0, yt.1) + t.ty
        let bottom = max(ys.0, ys.1) + max(yt.0, yt.1) + t.ty
        let mapped = RenderRect(x: left, y: top, w: right - left, h: bottom - top)
        return mapped.isFinite ? mapped : nil
    }

    /// Whether two of `areas` can share a pixel. Neighbors that touch may,
    /// where their edge falls inside one.
    private static func overlap(_ areas: [RenderRect]) -> Bool {
        for (index, a) in areas.enumerated() {
            for b in areas[..<index]
            where a.x < b.x + b.w + 1 && b.x < a.x + a.w + 1
                && a.y < b.y + b.h + 1 && b.y < a.y + a.h + 1
            {
                return true
            }
        }
        return false
    }
}

extension RenderRect {
    fileprivate var isFinite: Bool {
        x.isFinite && y.isFinite && w.isFinite && h.isFinite
    }
}
