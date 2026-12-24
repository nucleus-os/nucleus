// zwp_pointer_constraints_v1 on the router. Two constraint kinds:
//   - zwp_locked_pointer_v1 — the cursor stays at one position while active; the
//     client receives no wl_pointer.motion but does receive relative_motion (the
//     mouselook path).
//   - zwp_confined_pointer_v1 — the cursor moves freely within a region; motion
//     keeps flowing, the cursor is just clamped.
//
// InputDispatch decides which constraint is active: that of the surface with the
// pointer, in the window with the keyboard, from when the pointer is in the
// constraint's region. A `oneshot` constraint that was active once is dead,
// while a `persistent` one can be active again. One constraint may exist per
// (surface, pointer): re-requesting raises already_constrained.

import RenderModel
import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch

@MainActor
@safe final class PointerConstraintsManager {
    /// Where an ended lock leaves the pointer, in its surface's coordinates.
    struct Place {
        let surface: WlSurface
        let x: Double
        let y: Double
    }

    /// The active constraint is no longer, and its lock left the pointer at `place`.
    struct End {
        let place: Place?
    }

    private var constraints = WeakObjectList<PointerConstraint>()
    private(set) weak var active: PointerConstraint?
    private var end: End?
    /// A constraint came, went or has another region.
    var changed: (() -> Void)?

    /// Whether no surface asks for a constraint.
    var isEmpty: Bool { constraints.isEmpty }

    fileprivate func add(_ constraint: PointerConstraint) {
        constraints.append(constraint)
        changed?()
    }

    fileprivate func remove(_ constraint: PointerConstraint) {
        constraints.remove(constraint)
        if constraint.isActive {
            active = nil
            end = End(place: constraint.place)
        }
        changed?()
    }

    func constraint(for surface: WlSurface) -> PointerConstraint? {
        constraints.first { $0.surface === surface }
    }

    /// Make `constraint` the active one, or none.
    func activate(_ constraint: PointerConstraint?) {
        guard constraint !== active else { return }
        if let ended = active {
            active = nil
            end = End(place: ended.place)
            ended.end()
        }
        if let constraint {
            active = constraint
            constraint.begin()
        }
    }

    /// How the active constraint ended, once.
    func takeEnd() -> End? {
        defer { end = nil }
        return end
    }

    fileprivate func prepareConstraint(
        surfaceRes: WaylandBorrowedObject<WlSurfaceServer>,
        regionRes: WaylandBorrowedObject<WlRegionServer>?,
        lifetimeRaw: UInt32,
        kind: PointerConstraint.Kind,
        onAlreadyConstrained: () -> Void
    ) -> (
        surface: WlSurface,
        lifetime: PointerConstraint.Lifetime,
        region: RegionSnapshot?
    )? {
        guard let surface = surfaceRes.owner(as: WlSurface.self) else { return nil }
        // already_constrained (code 1): one constraint per (surface, pointer).
        guard constraint(for: surface) == nil else {
            onAlreadyConstrained()
            return nil
        }
        let lifetime: PointerConstraint.Lifetime = (lifetimeRaw == 2) ? .persistent : .oneshot
        let region = regionRes?.owner(as: WlRegion.self)?.snapshot()
        return (surface, lifetime, region)
    }
}

// The zwp_pointer_constraints_v1 manager owner is shared across every bound resource, so
// already_constrained is posted on the specific request `resource`.
extension PointerConstraintsManager: ZwpPointerConstraintsV1Requests {
    func lockPointer(
        _ request: WaylandRequest<ZwpPointerConstraintsV1Server>,
        id: WlNewId<ZwpLockedPointerV1Server>,
        surface: WaylandBorrowedObject<WlSurfaceServer>,
        pointer: WaylandBorrowedObject<WlPointerServer>,
        region: WaylandBorrowedObject<WlRegionServer>?, lifetime: ZwpPointerConstraintsV1Lifetime
    ) {
        guard
            let prepared = prepareConstraint(
                surfaceRes: surface,
                regionRes: region,
                lifetimeRaw: lifetime.rawValue,
                kind: .locked,
                onAlreadyConstrained: {
                    request.postError(
                        .alreadyConstrained,
                        message: "pointer already constrained for surface")
                })
        else { return }
        _ = id.create(
            owner: { handle in
                PointerConstraint(
                    resource: .locked(handle),
                    manager: self,
                    surface: prepared.surface,
                    kind: .locked,
                    lifetime: prepared.lifetime,
                    region: prepared.region)
            },
            installed: { constraint in
                prepared.surface.addCommitObserver(constraint)
                self.add(constraint)
            })
    }

    func confinePointer(
        _ request: WaylandRequest<ZwpPointerConstraintsV1Server>,
        id: WlNewId<ZwpConfinedPointerV1Server>,
        surface: WaylandBorrowedObject<WlSurfaceServer>,
        pointer: WaylandBorrowedObject<WlPointerServer>,
        region: WaylandBorrowedObject<WlRegionServer>?, lifetime: ZwpPointerConstraintsV1Lifetime
    ) {
        guard
            let prepared = prepareConstraint(
                surfaceRes: surface,
                regionRes: region,
                lifetimeRaw: lifetime.rawValue,
                kind: .confined,
                onAlreadyConstrained: {
                    request.postError(
                        .alreadyConstrained,
                        message: "pointer already constrained for surface")
                })
        else { return }
        _ = id.create(
            owner: { handle in
                PointerConstraint(
                    resource: .confined(handle),
                    manager: self,
                    surface: prepared.surface,
                    kind: .confined,
                    lifetime: prepared.lifetime,
                    region: prepared.region)
            },
            installed: { constraint in
                prepared.surface.addCommitObserver(constraint)
                self.add(constraint)
            })
    }
}

/// zwp_locked_pointer_v1 / zwp_confined_pointer_v1 resource owner (Rule 9). Holds
/// the constraint's lifetime/active/dead state and a weak back-link to its surface.
@MainActor
@safe final class PointerConstraint {
    enum Kind { case locked, confined }
    enum Lifetime { case oneshot, persistent }

    private weak var manager: PointerConstraintsManager?
    private(set) weak var surface: WlSurface?
    let kind: Kind
    private let lifetime: Lifetime
    fileprivate private(set) var isActive = false
    /// A oneshot constraint that was active once cannot be again.
    private(set) var isDead = false
    private var region: RegionSnapshot?
    /// Locked-only: where the client drew its own cursor (surface-local).
    private var hint: (x: Double, y: Double)?
    /// What the surface's next commit applies.
    private var pendingRegion: RegionSnapshot??
    private var pendingHint: (x: Double, y: Double)?
    @MainActor
    enum Resource {
        case locked(WaylandResourceHandle<ZwpLockedPointerV1Server>)
        case confined(
            WaylandResourceHandle<ZwpConfinedPointerV1Server>)

    }
    private let resource: Resource

    init(
        resource: Resource,
        manager: PointerConstraintsManager, surface: WlSurface,
        kind: Kind, lifetime: Lifetime, region: RegionSnapshot?
    ) {
        self.resource = resource
        self.manager = manager
        self.surface = surface
        self.kind = kind
        self.lifetime = lifetime
        self.region = region
    }

    /// The part of the surface the constraint is for, in the client's
    /// coordinates: where the surface takes input, in the region asked for.
    var area: Region {
        guard let surface else { return Region() }
        let scale = surface.clientScale
        var area = Region(
            RegionRect(
                x: 0, y: 0,
                width: Int32(clamping: Int((surface.committedLogicalWidth * scale).rounded(.up))),
                height: Int32(
                    clamping: Int((surface.committedLogicalHeight * scale).rounded(.up)))))
        if let input = surface.inputRegion { area = area.intersection(input.region) }
        if let region { area = area.intersection(region.region) }
        return area
    }

    fileprivate var place: PointerConstraintsManager.Place? {
        guard let hint, let surface else { return nil }
        return PointerConstraintsManager.Place(surface: surface, x: hint.x, y: hint.y)
    }

    fileprivate func begin() {
        isActive = true
        switch resource {
        case .locked(let handle): handle.sendLocked()
        case .confined(let handle): handle.sendConfined()
        }
    }

    fileprivate func end() {
        isActive = false
        isDead = lifetime == .oneshot
        switch resource {
        case .locked(let handle): handle.sendUnlocked()
        case .confined(let handle): handle.sendUnconfined()
        }
    }

    isolated deinit {
        surface?.removeCommitObserver(self)
        manager?.remove(self)
    }
}

extension PointerConstraint: WlSurfaceCommitObserver {
    func captureSurfaceCommit(
        _ surface: WlSurface,
        bufferAttached: Bool,
        attachedBufferIsNonNull: Bool,
        attachedBufferSupportsExplicitSync: Bool,
        aux: inout SurfaceAuxState,
        effects: inout [() -> Void]
    ) -> Bool {
        if let hint = pendingHint {
            pendingHint = nil
            effects.append { [weak self] in self?.hint = hint }
        }
        if let region = pendingRegion {
            pendingRegion = nil
            effects.append { [weak self] in
                self?.region = region
                self?.manager?.changed?()
            }
        }
        return true
    }
}

// Per-resource owner for both constraint kinds. locked adds set_cursor_position_hint;
// both share set_region (one implementation satisfies both protocol requirements).
extension PointerConstraint: ZwpLockedPointerV1Requests, ZwpConfinedPointerV1Requests {
    // Both protocols default `destroy`; conforming to both makes that default ambiguous, so pin it
    // explicitly (plain teardown — the constraint's release runs in deinit when the owner is freed).
    func destroy(_ request: WaylandRequest<ZwpLockedPointerV1Server>) {
        request.destroy()
    }

    func destroy(_ request: WaylandRequest<ZwpConfinedPointerV1Server>) {
        request.destroy()
    }

    func setCursorPositionHint(
        _ request: WaylandRequest<ZwpLockedPointerV1Server>, surface_x: Double, surface_y: Double
    ) {
        pendingHint = (surface_x, surface_y)
    }

    func setRegion(
        _ request: WaylandRequest<ZwpLockedPointerV1Server>,
        region: WaylandBorrowedObject<WlRegionServer>?
    ) {
        setRegion(region)
    }

    func setRegion(
        _ request: WaylandRequest<ZwpConfinedPointerV1Server>,
        region: WaylandBorrowedObject<WlRegionServer>?
    ) {
        setRegion(region)
    }

    private func setRegion(_ regionObject: WaylandBorrowedObject<WlRegionServer>?) {
        pendingRegion = .some(regionObject?.owner(as: WlRegion.self)?.snapshot())
    }
}

extension Region {
    /// The point nearest `target` that a pointer at `start` can move to without
    /// leaving the region. A pointer outside it can go to any part.
    func nearest(to target: (x: Double, y: Double), from start: (x: Double, y: Double)) -> (
        x: Double, y: Double
    )? {
        var reach = rectangles.filter {
            Region($0).contains(x: start.x, y: start.y)
        }
        var rest = rectangles
        if reach.isEmpty {
            reach = rectangles
        } else {
            rest.removeAll { reach.contains($0) }
            var next = 0
            while next < reach.count {
                let from = reach[next]
                next += 1
                rest.removeAll { rect in
                    guard Self.areJoined(from, rect) else { return false }
                    reach.append(rect)
                    return true
                }
            }
        }
        // The last place in a rectangle a wl_fixed can name.
        let step = 1.0 / 256
        return reach.map { rect in
            let x = min(max(target.x, Double(rect.x)), Double(rect.x) + Double(rect.width) - step)
            let y = min(max(target.y, Double(rect.y)), Double(rect.y) + Double(rect.height) - step)
            return (x: x, y: y)
        }
        .min {
            hypotenuseSquared($0, target) < hypotenuseSquared($1, target)
        }
    }

    /// Whether two rectangles of a region share a part of an edge.
    private static func areJoined(_ a: RegionRect, _ b: RegionRect) -> Bool {
        func overlap(_ a: Int32, _ aLength: Int32, _ b: Int32, _ bLength: Int32) -> Int64 {
            min(Int64(a) + Int64(aLength), Int64(b) + Int64(bLength)) - max(Int64(a), Int64(b))
        }
        let across = overlap(a.x, a.width, b.x, b.width)
        let down = overlap(a.y, a.height, b.y, b.height)
        return across >= 0 && down >= 0 && across + down > 0
    }
}

private func hypotenuseSquared(
    _ a: (x: Double, y: Double), _ b: (x: Double, y: Double)
) -> Double {
    (a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)
}
