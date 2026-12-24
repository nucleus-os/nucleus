internal import Layers

/// Where a surface lies in the window it is part of. Drawing and input both go
/// by it, for a subsurface and a popup at any depth.
struct SurfacePlace {
    /// The popup the surface is, or is a subsurface of.
    let popup: XdgPopup?
    /// The surface's corner from the corner of the window's content, in points.
    /// Content starts inside the margins its client declares, and so does a
    /// popup's.
    let origin: GeometryPoint
}

extension WlSurface {
    var popup: XdgPopup? { (role as? XdgSurface)?.popup }

    /// Where the content starts in the surface, past the margins the client
    /// draws its own shadow in.
    var contentStart: GeometryPoint {
        let geometry = (role as? XdgSurface)?.windowGeometry
        return GeometryPoint(x: Double(geometry?.x ?? 0), y: Double(geometry?.y ?? 0))
    }

    var placeInWindow: SurfacePlace {
        var x = 0.0
        var y = 0.0
        var owner = self
        while let parent = owner.subsurfaceParent {
            x += Double(owner.subsurfaceX)
            y += Double(owner.subsurfaceY)
            owner = parent
        }
        x -= owner.contentStart.x
        y -= owner.contentStart.y
        let popup = owner.popup
        // A popup is placed from its parent's content to its own.
        var next = popup
        while let current = next {
            x += Double(current.position.x)
            y += Double(current.position.y)
            next = current.parentSurface?.popup
        }
        return SurfacePlace(popup: popup, origin: GeometryPoint(x: x, y: y))
    }

    /// The popups over this surface that show, and those over them, each below
    /// the ones opened after it.
    var popupsAbove: [ShownPopup] {
        popups.flatMap { popup -> [ShownPopup] in
            guard popup.takesInput, let surface = popup.xdgSurface?.surface else { return [] }
            return [ShownPopup(surfaceID: surface.objectId, origin: surface.placeInWindow.origin)]
                + surface.popupsAbove
        }
    }
}
