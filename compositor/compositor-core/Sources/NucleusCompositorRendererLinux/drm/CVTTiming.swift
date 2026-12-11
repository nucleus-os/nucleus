import NucleusCompositorDrmC

/// A display timing generated with VESA Coordinated Video Timings (CVT 1.1,
/// standard blanking), the formula `cvt` and the kernel's `drm_cvt_mode`
/// implement, for a mode a connector does not list.
///
/// The active width is kept exact; the blanking is computed for the width
/// rounded down to CVT's 8-pixel granularity, so a width such as 1366 keeps
/// the blanking of 1360 rather than shrinking the picture.
package struct CVTTiming: Sendable, Hashable {
    /// Pixel clock in kilohertz.
    package var clockKHz: UInt32
    package var hdisplay: UInt16
    package var hsyncStart: UInt16
    package var hsyncEnd: UInt16
    package var htotal: UInt16
    package var vdisplay: UInt16
    package var vsyncStart: UInt16
    package var vsyncEnd: UInt16
    package var vtotal: UInt16

    private static let granularity = 8
    private static let minimumVSyncAndBackPorchMicroseconds = 550.0
    private static let minimumVerticalPorch = 3
    private static let minimumVerticalBackPorch = 6
    private static let hsyncPercentage = 8
    private static let clockStepKHz = 250
    /// The blanking formula's M' and C' terms: M·K/256 and (C−J)·K/256 + J
    /// for CVT's M = 600, C = 40, K = 128, J = 20.
    private static let mPrime = 300.0
    private static let cPrime = 30.0

    /// The timing for `width`×`height` at `refreshHz`, or nil when no CVT
    /// timing fits the kernel's 16-bit mode fields.
    package init?(width: UInt32, height: UInt32, refreshHz: Double) {
        guard width >= 64, height >= 64, refreshHz > 0, refreshHz <= 1_000 else { return nil }
        let width = Int(width)
        let height = Int(height)
        let rounded = width - width % Self.granularity

        // The vertical sync width names the aspect ratio.
        let vsync: Int =
            if height % 3 == 0 && height * 4 / 3 == rounded {
                4
            } else if height % 9 == 0 && height * 16 / 9 == rounded {
                5
            } else if height % 10 == 0 && height * 16 / 10 == rounded {
                6
            } else if height % 4 == 0 && height * 5 / 4 == rounded {
                7
            } else if height % 9 == 0 && height * 15 / 9 == rounded {
                7
            } else {
                10
            }

        let hperiod =
            (1_000_000.0 / refreshHz - Self.minimumVSyncAndBackPorchMicroseconds)
            / Double(height + Self.minimumVerticalPorch)
        guard hperiod > 0 else { return nil }
        let syncAndBackPorch = max(
            Int(Self.minimumVSyncAndBackPorchMicroseconds / hperiod) + 1,
            vsync + Self.minimumVerticalBackPorch)
        let vtotal = height + syncAndBackPorch + Self.minimumVerticalPorch

        let blankPercentage = max(Self.cPrime - Self.mPrime * hperiod / 1_000, 20)
        var hblank = Int(Double(rounded) * blankPercentage / (100 - blankPercentage))
        hblank -= hblank % (2 * Self.granularity)
        let roundedTotal = rounded + hblank
        var clock = Int(Double(roundedTotal) * 1_000 / hperiod)
        clock -= clock % Self.clockStepKHz
        var hsync = roundedTotal * Self.hsyncPercentage / 100
        hsync -= hsync % Self.granularity
        let extra = width - rounded
        let hsyncEnd = rounded + hblank / 2 + extra
        let htotal = roundedTotal + extra

        guard htotal <= Int(UInt16.max), vtotal <= Int(UInt16.max), clock > 0 else { return nil }
        // The extra columns keep the line period: the clock grows with them.
        clockKHz = UInt32(clock * htotal / roundedTotal)
        hdisplay = UInt16(width)
        self.hsyncEnd = UInt16(hsyncEnd)
        hsyncStart = UInt16(hsyncEnd - hsync)
        self.htotal = UInt16(htotal)
        vdisplay = UInt16(height)
        vsyncStart = UInt16(height + Self.minimumVerticalPorch)
        vsyncEnd = UInt16(height + Self.minimumVerticalPorch + vsync)
        self.vtotal = UInt16(vtotal)
    }

    /// The refresh the timing achieves, in millihertz.
    package var refreshMhz: Int32 {
        let frame = UInt64(htotal) * UInt64(vtotal)
        return Int32(clamping: (UInt64(clockKHz) * 1_000_000 + frame / 2) / frame)
    }

    /// The timing as a connector mode.
    package var mode: ConnectorMode {
        ConnectorMode(
            pixelWidth: UInt32(hdisplay), pixelHeight: UInt32(vdisplay), refreshMhz: refreshMhz)
    }

    /// The kernel mode record for this timing: user-defined, negative
    /// horizontal and positive vertical sync, as CVT's standard blanking
    /// signals.
    var modeInfo: DrmModeInfo {
        var info = drmModeModeInfo()
        info.clock = clockKHz
        info.hdisplay = hdisplay
        info.hsync_start = hsyncStart
        info.hsync_end = hsyncEnd
        info.htotal = htotal
        info.vdisplay = vdisplay
        info.vsync_start = vsyncStart
        info.vsync_end = vsyncEnd
        info.vtotal = vtotal
        info.vrefresh = UInt32((refreshMhz + 500) / 1_000)
        info.flags = UInt32(DRM_MODE_FLAG_NHSYNC) | UInt32(DRM_MODE_FLAG_PVSYNC)
        info.type = UInt32(DRM_MODE_TYPE_USERDEF)
        let name = Array("\(hdisplay)x\(vdisplay)".utf8.prefix(31))
        withUnsafeMutableBytes(of: &info.name) { bytes in
            for (index, byte) in name.enumerated() { unsafe bytes[index] = byte }
        }
        return DrmModeInfo(info)
    }
}
