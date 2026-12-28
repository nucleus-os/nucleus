// ext_background_effect_manager_v1 on the router. The staging successor to KDE
// blur: a client requests a background blur region for a surface, double-buffered
// with the surface's content (the surface publishes it on wl_surface.commit).
// The manager advertises its capabilities on bind.
//
// The router owns the request/latch mechanics and publishes the committed region
// through SceneFeeder into the renderer's backdrop-effect plan.

import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch

/// The render seam for ext-background-effect. `region` nil = no blur.
@MainActor
protocol BackgroundEffectDelegate: AnyObject {
    func backgroundBlurRegionUpdated(surfaceID: UInt32, region: RegionSnapshot?)
}

@MainActor
final class ExtBackgroundEffectManager {
    weak var delegate: (any BackgroundEffectDelegate)?
    /// Advertised capability bitfield (capability.blur = 1).
    var capabilities: UInt32 = 1

    fileprivate func publish(surfaceID: UInt32, region: RegionSnapshot?) {
        delegate?.backgroundBlurRegionUpdated(surfaceID: surfaceID, region: region)
    }
}

extension ExtBackgroundEffectManager: ExtBackgroundEffectManagerV1Requests {
    // get_background_effect(id, surface): one per surface (background_effect_exists = 0).
    func getBackgroundEffect(
        _ request: WaylandRequest<ExtBackgroundEffectManagerV1Server>,
        id: WlNewId<ExtBackgroundEffectSurfaceV1Server>,
        surface surfaceRes: WaylandBorrowedObject<WlSurfaceServer>
    ) {
        guard let surface = surfaceRes.owner(as: WlSurface.self) else { return }
        guard surface.claimAux(.backgroundEffect) else {
            request.postError(
                .backgroundEffectExists, message: "surface already has a background effect")
            return
        }
        guard
            id.create(
                owner: { _ in ExtBackgroundEffectSurface(manager: self, surface: surface) }) != nil
        else {
            surface.releaseAux(.backgroundEffect)
            return
        }
    }
}

/// ext_background_effect_surface_v1 owner (Rule 9). Double-buffered blur region:
/// the surface's next commit publishes what set_blur_region last asked for, or
/// that there is none once the object is gone.
@MainActor
final class ExtBackgroundEffectSurface {
    private weak var manager: ExtBackgroundEffectManager?
    private weak var surface: WlSurface?
    /// Whether it ever asked for anything, which its destruction then takes back.
    private var hasAsked = false

    init(manager: ExtBackgroundEffectManager, surface: WlSurface) {
        self.manager = manager
        self.surface = surface
    }

    private func ask(for region: RegionSnapshot?, of surface: WlSurface) {
        let surfaceID = surface.objectId
        surface.setPendingEffect(.backgroundEffect) { [weak manager] in
            manager?.publish(surfaceID: surfaceID, region: region)
        }
    }

    isolated deinit {
        guard let surface else { return }
        if hasAsked { ask(for: nil, of: surface) }
        surface.releaseAux(.backgroundEffect)
    }
}

extension ExtBackgroundEffectSurface: ExtBackgroundEffectSurfaceV1Requests {
    // set_blur_region(region): null region = no blur.
    func setBlurRegion(
        _ request: WaylandRequest<ExtBackgroundEffectSurfaceV1Server>,
        region regionRes: WaylandBorrowedObject<WlRegionServer>?
    ) {
        guard let surface else {
            // surface_destroyed
            request.postError(.surfaceDestroyed, message: "wl_surface was destroyed")
            return
        }
        hasAsked = true
        ask(for: regionRes?.owner(as: WlRegion.self)?.snapshot(), of: surface)
    }
}
