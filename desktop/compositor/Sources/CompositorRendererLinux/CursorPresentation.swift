internal import NucleusRendering
internal import Renderer

/// Exactly one image path per output. The display retains its previous
/// cursor until a commit changes both the primary and the cursor plane.
struct CursorPresentation {
    /// The cursor the last accepted commit shows, on either path.
    private(set) var shown: OutputCursor?
    /// `shown` where the primary image contains it.
    private(set) var composed: OutputCursor?
    /// The image the plane last refused. It gets a new attempt after the
    /// output has shown another, or none.
    private var rejectedImage: UInt64?

    /// Whether showing `image` takes a commit: it differs from what shows, or
    /// its plane refused it and the primary does not contain it yet.
    func needsPresent(of image: OutputCursor?) -> Bool {
        shown != image || (composed == nil && isRejected(image))
    }

    /// Whether the plane can take `image` while the primary stays as it is.
    func canCommitPlaneAlone(_ image: OutputCursor?) -> Bool {
        composed == nil && !isRejected(image)
    }

    private func isRejected(_ image: OutputCursor?) -> Bool {
        image.map { $0.generation == rejectedImage } ?? false
    }

    /// If the plane cannot represent `image`, the primary must contain it. A
    /// fresh image gets a new attempt on the same plane.
    func plan(_ image: OutputCursor?, prepare: (OutputCursor) -> DrmCursorCommit?) -> CursorPlan {
        guard let image else { return .hidden }
        if !isRejected(image), let plane = prepare(image) { return .plane(plane) }
        return .composed(image)
    }

    mutating func rejectPlane(for image: OutputCursor?) { rejectedImage = image?.generation }

    /// A commit shows `image` as `plan` laid it out.
    mutating func accept(_ image: OutputCursor?, as plan: CursorPlan) {
        if !isRejected(image) { rejectedImage = nil }
        shown = image
        composed = plan.image
    }
}

enum CursorPlan {
    case hidden
    case plane(DrmCursorCommit)
    case composed(OutputCursor)

    var image: OutputCursor? {
        if case .composed(let image) = self { return image }
        return nil
    }

    var plane: DrmCursorCommit {
        if case .plane(let plane) = self { return plane }
        return .hidden
    }
}
