internal import NucleusRendering
internal import NucleusRenderer

/// Exactly one image path per output. The display retains its previous
/// cursor until a commit changes both the primary and the cursor plane.
struct CursorPresentation {
    private(set) var desired: OutputCursor?
    private(set) var composed: OutputCursor?
    private var rejectedImage: UInt64?

    var canCommitPlaneAlone: Bool {
        composed == nil && (desired == nil || desired?.generation != rejectedImage)
    }

    mutating func update(_ image: OutputCursor?) -> Bool {
        guard desired != image else { return false }
        if desired?.generation != image?.generation { rejectedImage = nil }
        desired = image
        return true
    }

    /// If the plane cannot represent this image, the primary must
    /// contain it. A fresh image gets a new attempt on the same plane.
    func plan(prepare: (OutputCursor) -> DrmCursorCommit?) -> CursorPlan {
        guard let desired else { return .hidden }
        if rejectedImage != desired.generation, let plane = prepare(desired) {
            return .plane(plane)
        }
        return .composed(desired)
    }

    mutating func rejectPlane() { rejectedImage = desired?.generation }

    mutating func accept(_ plan: CursorPlan) {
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
