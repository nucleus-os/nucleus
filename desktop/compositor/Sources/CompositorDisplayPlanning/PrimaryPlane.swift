/// A scene can offer a single fullscreen root when every sample comes
/// from that root. The presentation backend still validates device support.
package enum ScanoutBlockReason: Sendable, Equatable {
    case sessionLocked
    case nativeOverlay
    case layerShell
    case toplevelAnimation
    case operationInFlight
    case remoteHost
    /// The output's final pass converts sRGB content: its display's color,
    /// night light, or a gamma ramp.
    case colorConversion

    package var name: String {
        switch self {
        case .sessionLocked: return "session locked"
        case .nativeOverlay: return "native overlay"
        case .layerShell: return "layer-shell surface"
        case .toplevelAnimation: return "toplevel animation"
        case .operationInFlight: return "operation in flight"
        case .remoteHost: return "remote host"
        case .colorConversion: return "color conversion"
        }
    }
}

/// The single childless fullscreen toplevel owning an output: its scanout buffer
/// id, its layout + eased geometry, and its committed surface attributes.
package struct FullscreenRootFacts: Sendable, Equatable {
    /// The root surface's compositor-wide object id.
    package var surfaceObjectID: UInt32
    package var rootClientSurfaceID: UInt64
    package var layoutX: Double
    package var layoutY: Double
    package var layoutWidth: UInt32
    package var layoutHeight: UInt32
    package var animatedX: Double
    package var animatedY: Double
    /// Whether the surface shows its buffer other than whole and upright: a
    /// viewport source that crops it, or a buffer transform. A viewport
    /// destination only sets the surface's size, which the size checks cover.
    package var remapsBuffer: Bool
    /// Whether the surface's opaque region covers it whole.
    package var declaredOpaque: Bool
    package var hasAlphaModifier: Bool
    package var currentWidth: UInt32
    package var currentHeight: UInt32
    package var dmabuf: ScanoutDmabufInfo?

    package init(
        surfaceObjectID: UInt32,
        rootClientSurfaceID: UInt64,
        layoutX: Double, layoutY: Double, layoutWidth: UInt32, layoutHeight: UInt32,
        animatedX: Double, animatedY: Double,
        remapsBuffer: Bool,
        declaredOpaque: Bool = false,
        hasAlphaModifier: Bool = false,
        currentWidth: UInt32, currentHeight: UInt32,
        dmabuf: ScanoutDmabufInfo?
    ) {
        self.surfaceObjectID = surfaceObjectID
        self.rootClientSurfaceID = rootClientSurfaceID
        self.layoutX = layoutX
        self.layoutY = layoutY
        self.layoutWidth = layoutWidth
        self.layoutHeight = layoutHeight
        self.animatedX = animatedX
        self.animatedY = animatedY
        self.remapsBuffer = remapsBuffer
        self.declaredOpaque = declaredOpaque
        self.hasAlphaModifier = hasAlphaModifier
        self.currentWidth = currentWidth
        self.currentHeight = currentHeight
        self.dmabuf = dmabuf
    }
}

/// One output's direct-scanout facts: the output-level block-reason inputs and the
/// fullscreen root candidate (nil when the output has no single childless fullscreen
/// toplevel). Output geometry is filled by the composition root from the `Display`.
package struct OutputScanoutFacts: Sendable, Equatable {
    package var sessionLocked = false
    package var notificationCount = 0
    package var hotkeyHasContent = false
    package var layerShellActiveOnOutput = false
    package var toplevelAnimationActiveOnOutput = false
    package var isShellOutput = false
    package var fullscreenRoot: FullscreenRootFacts?
    /// The surface offered the output's scanout layouts to allocate in: the
    /// root of its topmost fullscreen window, while that root has no
    /// subsurface. Unlike `fullscreenRoot` it stays while a popup or
    /// anything else covers the window for a while, since no other
    /// allocation would scan out then either.
    package var allocationCandidate: UInt32?

    package init() {}
}

package func scanoutBlockReason(_ inputs: OutputScanoutFacts) -> ScanoutBlockReason? {
    if inputs.sessionLocked { return .sessionLocked }
    if inputs.isShellOutput && (inputs.notificationCount > 0 || inputs.hotkeyHasContent) {
        return .nativeOverlay
    }
    if inputs.layerShellActiveOnOutput { return .layerShell }
    if inputs.toplevelAnimationActiveOnOutput { return .toplevelAnimation }
    return nil
}

package struct ScanoutDmabufInfo: Sendable, Equatable {
    package var format: UInt32
    package var modifier: UInt64
    package var width: UInt32
    package var height: UInt32

    package init(format: UInt32, modifier: UInt64, width: UInt32, height: UInt32) {
        self.format = format
        self.modifier = modifier
        self.width = width
        self.height = height
    }
}

/// The root surface's scanout-relevant attributes (the live Wayland surface state
/// feeds these each frame).
package struct ScanoutSurfaceInfo: Sendable, Equatable {
    package var remapsBuffer = false
    /// Whether the surface's opaque region covers it whole, so a buffer with
    /// alpha may scan out ignoring it.
    package var declaredOpaque = false
    package var hasAlphaModifier = false
    package var currentWidth: UInt32 = 0
    package var currentHeight: UInt32 = 0
    package var dmabuf: ScanoutDmabufInfo?

    package init(
        remapsBuffer: Bool = false,
        declaredOpaque: Bool = false,
        hasAlphaModifier: Bool = false,
        currentWidth: UInt32 = 0,
        currentHeight: UInt32 = 0,
        dmabuf: ScanoutDmabufInfo? = nil
    ) {
        self.remapsBuffer = remapsBuffer
        self.declaredOpaque = declaredOpaque
        self.hasAlphaModifier = hasAlphaModifier
        self.currentWidth = currentWidth
        self.currentHeight = currentHeight
        self.dmabuf = dmabuf
    }
}

/// The fullscreen candidate's output + layout geometry. Mirrors
/// `FullscreenCandidate` (minus the scene-tree handles the promotion builder
/// needs).
package struct FullscreenCandidate: Sendable, Equatable {
    package var outputLogicalX: Double
    package var outputLogicalY: Double
    package var outputLogicalWidth: Double
    package var outputLogicalHeight: Double
    package var outputWidth: UInt32
    package var outputHeight: UInt32
    package var layoutX: Double
    package var layoutY: Double
    package var layoutWidth: UInt32
    package var layoutHeight: UInt32
    package var animatedX: Double
    package var animatedY: Double

    package init(
        outputLogicalX: Double, outputLogicalY: Double,
        outputLogicalWidth: Double, outputLogicalHeight: Double,
        outputWidth: UInt32, outputHeight: UInt32,
        layoutX: Double, layoutY: Double,
        layoutWidth: UInt32, layoutHeight: UInt32,
        animatedX: Double, animatedY: Double
    ) {
        self.outputLogicalX = outputLogicalX
        self.outputLogicalY = outputLogicalY
        self.outputLogicalWidth = outputLogicalWidth
        self.outputLogicalHeight = outputLogicalHeight
        self.outputWidth = outputWidth
        self.outputHeight = outputHeight
        self.layoutX = layoutX
        self.layoutY = layoutY
        self.layoutWidth = layoutWidth
        self.layoutHeight = layoutHeight
        self.animatedX = animatedX
        self.animatedY = animatedY
    }
}

private func approxEqual(_ a: Double, _ b: Double) -> Bool {
    abs(a - b) <= 0.01
}

/// What an output's primary plane may show by itself: a fullscreen client's
/// buffer, with what stands in its way.
package struct ScanoutCandidate: Sendable, Equatable {
    package let blocked: ScanoutBlockReason?
    package var candidate: FullscreenCandidate
    package var surface: ScanoutSurfaceInfo?
    package var rootClientSurfaceID: UInt64

    package init(
        inputs: OutputScanoutFacts,
        candidate: FullscreenCandidate,
        surface: ScanoutSurfaceInfo?,
        rootClientSurfaceID: UInt64
    ) {
        self.blocked = scanoutBlockReason(inputs)
        self.candidate = candidate
        self.surface = surface
        self.rootClientSurfaceID = rootClientSurfaceID
    }
}

extension FullscreenCandidate {
    /// The output's logical width in the whole points a fullscreen window
    /// is configured to: rounded up.
    package var wholePointWidth: UInt32 { UInt32(max(1, outputLogicalWidth.rounded(.up))) }
    package var wholePointHeight: UInt32 { UInt32(max(1, outputLogicalHeight.rounded(.up))) }

    /// The buffer widths a fullscreen client renders at the output's scale:
    /// the mode's width, up to its whole-point width at that scale.
    package var bufferWidths: ClosedRange<UInt32> {
        Self.bufferExtents(outputWidth, logical: outputLogicalWidth, whole: wholePointWidth)
    }
    package var bufferHeights: ClosedRange<UInt32> {
        Self.bufferExtents(outputHeight, logical: outputLogicalHeight, whole: wholePointHeight)
    }

    private static func bufferExtents(
        _ pixels: UInt32, logical: Double, whole: UInt32
    ) -> ClosedRange<UInt32> {
        guard logical > 0 else { return pixels...pixels }
        let scale = Double(pixels) / logical
        return pixels...max(pixels, UInt32((Double(whole) * scale).rounded()))
    }

    /// Whether the window's laid-out frame is the output's.
    package var layoutFillsOutput: Bool {
        approxEqual(layoutX, outputLogicalX)
            && approxEqual(layoutY, outputLogicalY)
            && layoutWidth == wholePointWidth
            && layoutHeight == wholePointHeight
    }

    /// Whether the window is drawn where it is laid out, not mid-motion.
    package var restsAtOutputOrigin: Bool {
        approxEqual(animatedX, outputLogicalX) && approxEqual(animatedY, outputLogicalY)
    }
}

extension ScanoutCandidate {
    /// Whether one client's window fills the output at rest with nothing
    /// composed over it: what variable refresh follows, whether its buffer
    /// scans out directly or through the output's final pass.
    package var clientFillsOutput: Bool {
        blocked == nil && clientSpansOutput
    }

    /// Whether one client's window fills the output at rest, whatever is
    /// composed over it.
    package var clientSpansOutput: Bool {
        candidate.layoutFillsOutput && candidate.restsAtOutputOrigin
    }
}

extension OutputScanoutFacts {
    package func primaryPlane(
        x: Double, y: Double,
        width: Double, height: Double, pixelWidth: UInt32, pixelHeight: UInt32
    ) -> ScanoutCandidate {
        let root = fullscreenRoot
        let geometry = FullscreenCandidate(
            outputLogicalX: x, outputLogicalY: y,
            outputLogicalWidth: width, outputLogicalHeight: height,
            outputWidth: pixelWidth, outputHeight: pixelHeight,
            layoutX: root?.layoutX ?? 0, layoutY: root?.layoutY ?? 0,
            layoutWidth: root?.layoutWidth ?? 0, layoutHeight: root?.layoutHeight ?? 0,
            animatedX: root?.animatedX ?? 0, animatedY: root?.animatedY ?? 0)
        let surface = root.map {
            ScanoutSurfaceInfo(
                remapsBuffer: $0.remapsBuffer, declaredOpaque: $0.declaredOpaque,
                hasAlphaModifier: $0.hasAlphaModifier, currentWidth: $0.currentWidth,
                currentHeight: $0.currentHeight, dmabuf: $0.dmabuf)
        }
        return ScanoutCandidate(
            inputs: self, candidate: geometry,
            surface: surface, rootClientSurfaceID: root?.rootClientSurfaceID ?? 0)
    }
}
