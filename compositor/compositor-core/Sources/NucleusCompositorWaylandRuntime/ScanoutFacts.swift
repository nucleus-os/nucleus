// Gather committed scene and buffer facts at the output latch.
package import NucleusCompositorDisplayPlanning
internal import NucleusCompositorServer
import struct NucleusGraphics.BufferPixelSize
import WaylandServer

extension WaylandRuntime {
    /// Hand linux-dmabuf this frame's direct-scanout candidates — each output's
    /// fullscreen root — so surface feedback offers those surfaces their
    /// output's scanout tranche, and drops it once they stop being one.
    package func refreshDmabufScanoutCandidates(_ facts: [UInt64: OutputScanoutFacts]) {
        let runtime = host.runtime
        var candidates: [UInt32: UInt64] = [:]
        for (outputID, output) in facts {
            if let root = output.fullscreenRoot {
                candidates[root.surfaceObjectID] = outputID
            }
        }
        runtime.dmabuf.refreshScanoutCandidates(candidates)
    }

    /// Gather the per-output direct-scanout facts from the live window model. Empty
    /// until the router is activated. `@MainActor`: the compositor loop calls it on
    /// the main thread each frame, before the render pass.
    package func scanoutFacts() -> [UInt64: OutputScanoutFacts] { host.scanoutFacts() }
}

extension RouterHost {
    func scanoutFacts() -> [UInt64: OutputScanoutFacts] {
        let server = self.server
        let runtime = self.runtime
        let compositor = runtime.compositor
        let locked = model.sessionLockGate.isActive()
        guard !server.layout.displays.isEmpty else { return [:] }
        let shellOutputID = server.spaces.overlayDisplayID(layout: server.layout)
        // A fullscreen window covers the layer surfaces below the overlay
        // layer on its output, which then leave it free to scan out.
        var occluded: [UInt64: Set<WindowID>] = [:]
        for occlusion in server.fullscreenOcclusion() {
            occluded[occlusion.output] = occlusion.occluded
        }

        var result: [UInt64: OutputScanoutFacts] = [:]
        for display in server.layout.displays {
            let outputID = display.id
            var facts = OutputScanoutFacts()
            facts.sessionLocked = locked
            facts.isShellOutput = (outputID == shellOutputID)
            facts.layerShellActiveOnOutput = server.windows.windows.contains {
                $0.source == .layerShell && $0.mapped && $0.currentOutputID == outputID
                    && !(occluded[outputID]?.contains($0.id) ?? false)
            }
            // The topmost fullscreen toplevel on this output, and whether the
            // scene author has any window on it in motion.
            var animating = false
            var fullscreenWindow: Window?
            for window in server.windows.windows where window.currentOutputID == outputID {
                if runtime.feeder.isAnimating(window) == true { animating = true }
                if window.activeFullscreen, fullscreenWindow == nil { fullscreenWindow = window }
            }
            facts.toplevelAnimationActiveOnOutput = animating

            // A candidate only when the fullscreen root is a single childless surface
            // (no live popup, no subsurface) — single-surface scanout shows exactly one
            // surface, so any child would be dropped.
            if let window = fullscreenWindow,
                let surface = compositor.surface(id: window.surfaceObjectId),
                compositor.popupCount(forParentSurfaceId: window.surfaceObjectId) == 0,
                surface.subsurfaceChildren.isEmpty
            {
                let presented = runtime.feeder.presentedFrame(of: window)
                facts.fullscreenRoot = Self.fullscreenRootFacts(
                    window: window, surface: surface, presented: presented)
            }
            result[outputID] = facts
        }
        return result
    }

    @MainActor private static func fullscreenRootFacts(
        window: Window, surface: WlSurface, presented: WindowRect
    ) -> FullscreenRootFacts {
        let layout = window.frame

        var dmabuf: ScanoutDmabufInfo?
        if let buffer = surface.currentBuffer,
            let owner = buffer.retainedSemanticOwner(
                as: DmabufBuffer.self)
        {
            let attrs = owner.attrs
            dmabuf = ScanoutDmabufInfo(
                format: attrs.format, modifier: attrs.modifier,
                width: UInt32(bitPattern: attrs.width), height: UInt32(bitPattern: attrs.height))
        }

        return FullscreenRootFacts(
            surfaceObjectID: surface.objectId,
            rootClientSurfaceID: UInt64(surface.renderClientSurfaceID),
            layoutX: layout.x, layoutY: layout.y,
            layoutWidth: layout.width, layoutHeight: layout.height,
            animatedX: presented.x, animatedY: presented.y,
            remapsBuffer: surfaceRemapsBuffer(
                pixels: BufferPixelSize(
                    width: dmabuf?.width ?? 0, height: dmabuf?.height ?? 0),
                bufferScale: surface.bufferScale, bufferTransform: surface.bufferTransform,
                viewportSource: surface.aux.viewportSource),
            declaredOpaque: surface.opaqueRegion?.region.contains(
                WlRect(
                    x: 0, y: 0, width: Int32(surface.committedLogicalWidth.rounded(.up)),
                    height: Int32(surface.committedLogicalHeight.rounded(.up)))) ?? false,
            hasAlphaModifier:
                surface.aux.alphaMultiplier != .max,
            currentWidth: UInt32(surface.committedLogicalWidth.rounded()),
            currentHeight: UInt32(surface.committedLogicalHeight.rounded()),
            dmabuf: dmabuf)
    }
}
