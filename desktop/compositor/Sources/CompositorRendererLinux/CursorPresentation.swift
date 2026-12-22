package import NucleusRendering

/// The largest image a cursor plane takes.
package struct CursorPlaneSize: Sendable, Equatable {
    package let width: UInt32
    package let height: UInt32

    package init(width: UInt32, height: UInt32) {
        self.width = width
        self.height = height
    }
}

/// What the desktop knows of one output's cursor: the newest it authorized,
/// what the frames hold of it, and the image the plane refused. The display
/// shows the cursor on its plane as it can; a frame holds it where the plane
/// cannot, and the plane takes it back in a frame's commit.
package struct CursorPresentation: Sendable {
    /// Nil where the output has no cursor plane.
    package let planeSize: CursorPlaneSize?
    /// The newest cursor the desktop authorized, and how; nil before the
    /// first.
    package private(set) var authorized: CursorPlan?
    /// The cursor the primary image holds, as the last accepted frame drew
    /// it.
    package private(set) var composed: OutputCursor?
    /// What the frame on its way to the display holds of the cursor, until the
    /// display answers.
    private var asked: CursorPlan?
    /// The newest image the plane refused, by generation. Every image has its
    /// own, so a refused one never comes back.
    private var refusedImage: UInt64?

    package init(planeSize: CursorPlaneSize?) { self.planeSize = planeSize }

    /// If the plane cannot represent `image`, the primary must hold it.
    package func plan(_ image: OutputCursor?) -> CursorPlan {
        guard let image else { return .hidden }
        return planeTakes(image) ? .plane(image) : .composed(image)
    }

    private func planeTakes(_ image: OutputCursor) -> Bool {
        guard let planeSize, image.generation != refusedImage else { return false }
        return image.width <= planeSize.width && image.height <= planeSize.height
    }

    /// Authorize `image`, which a move may show with a frame presenting at
    /// `expectedFrameNs`, or which a frame asked for with it carries.
    /// Returns what the display is to hear; nil where it has it already.
    package mutating func authorize(
        _ image: OutputCursor?, expectedFrameNs: UInt64?, withFrame: Bool = false
    ) -> CursorAuthorization? {
        let plan = plan(image)
        guard plan != authorized else { return nil }
        authorized = plan
        return CursorAuthorization(
            plan: plan, expectedFrameNs: expectedFrameNs, withFrame: withFrame)
    }

    /// Whether only a frame shows the authorized cursor: the image holds, or
    /// the frame on its way will hold, other than the cursor it has to.
    package var needsFrame: Bool {
        guard let authorized else { return false }
        return authorized.composed != (asked.map(\.composed) ?? composed)
    }

    /// Whether a frame asked with `plan` changes what the image holds of the
    /// cursor.
    package func changesImage(_ plan: CursorPlan) -> Bool { plan.composed != composed }

    /// A frame holding the cursor as `plan` has it is on its way.
    package mutating func ask(_ plan: CursorPlan) { asked = plan }

    /// The display answered the frame asked with `plan`: it took it, or not.
    package mutating func settle(_ plan: CursorPlan, accepted: Bool) {
        asked = nil
        if accepted { composed = plan.composed }
    }

    /// The plane refused the image of generation `refused`, which only a
    /// frame shows from now on. Returns what the display is to hear where
    /// that changes the authorized cursor's plan.
    package mutating func refusePlane(_ refused: UInt64) -> CursorAuthorization? {
        refusedImage = refused
        guard let image = authorized?.image, image.generation == refused else { return nil }
        let plan = plan(image)
        guard plan != authorized else { return nil }
        authorized = plan
        return CursorAuthorization(plan: plan, expectedFrameNs: nil)
    }
}

/// Where a commit shows the cursor.
package enum CursorPlan: Sendable, Equatable {
    case hidden
    case plane(OutputCursor)
    case composed(OutputCursor)

    /// The image, wherever it is shown.
    package var image: OutputCursor? {
        switch self {
        case .hidden: nil
        case .plane(let image), .composed(let image): image
        }
    }

    /// The image the primary contains.
    package var composed: OutputCursor? {
        if case .composed(let image) = self { image } else { nil }
    }

    package var isOnPlane: Bool {
        if case .plane = self { true } else { false }
    }
}
