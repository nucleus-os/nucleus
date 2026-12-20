internal import NucleusRendering
internal import Renderer

/// The largest image a cursor plane takes.
struct CursorPlaneSize: Sendable, Equatable {
    let width: UInt32
    let height: UInt32
}

/// Exactly one image path per output. The display retains its previous
/// cursor until a commit changes both the primary and the cursor plane.
struct CursorPresentation {
    /// Nil where the output has no cursor plane.
    let planeSize: CursorPlaneSize?
    /// The cursor the last accepted commit shows, on either path.
    private(set) var shown: OutputCursor?
    /// `shown` where the primary image contains it.
    private(set) var composed: OutputCursor?
    /// The image the plane last refused. It gets a new attempt after the
    /// output has shown another, or none.
    private var rejectedImage: UInt64?

    init(planeSize: CursorPlaneSize?) { self.planeSize = planeSize }

    /// Whether showing `image` takes a commit: it differs from what shows, or
    /// its plane refused it and the primary does not contain it yet.
    func needsPresent(of image: OutputCursor?) -> Bool {
        shown != image || (composed == nil && isRejected(image))
    }

    /// Whether the plane can take `image` while the primary stays as it is;
    /// nil hides the cursor.
    func canCommitPlaneAlone(_ image: OutputCursor?) -> Bool {
        guard planeSize != nil, composed == nil else { return false }
        return image.map { planeTakes($0) } ?? true
    }

    private func isRejected(_ image: OutputCursor?) -> Bool {
        image.map { $0.generation == rejectedImage } ?? false
    }

    private func planeTakes(_ image: OutputCursor) -> Bool {
        guard let planeSize, !isRejected(image) else { return false }
        return image.width <= planeSize.width && image.height <= planeSize.height
    }

    /// If the plane cannot represent `image`, the primary must contain it. A
    /// fresh image gets a new attempt on the same plane.
    func plan(_ image: OutputCursor?) -> CursorPlan {
        guard let image else { return .hidden }
        return planeTakes(image) ? .plane(image) : .composed(image)
    }

    /// The plane did not take the image that `plan` gives it.
    mutating func rejectPlane(of plan: CursorPlan) { rejectedImage = plan.image?.generation }

    /// A commit shows the cursor as `plan` has it.
    mutating func accept(_ plan: CursorPlan) {
        if !isRejected(plan.image) { rejectedImage = nil }
        shown = plan.image
        composed = plan.composed
    }
}

/// Where a commit shows the cursor.
enum CursorPlan: Sendable {
    case hidden
    case plane(OutputCursor)
    case composed(OutputCursor)

    /// The image, wherever it is shown.
    var image: OutputCursor? {
        switch self {
        case .hidden: nil
        case .plane(let image), .composed(let image): image
        }
    }

    /// The image the primary contains.
    var composed: OutputCursor? {
        if case .composed(let image) = self { image } else { nil }
    }

    var isOnPlane: Bool {
        if case .plane = self { true } else { false }
    }
}
