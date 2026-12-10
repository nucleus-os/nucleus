import NucleusCompositorServer

/// The state of an output a protocol test builds directly, without the
/// output topology owner.
func testOutput(
    id: UInt64 = 0,
    x: Double = 0,
    y: Double = 0,
    physicalWidthMM: Int32 = 0,
    physicalHeightMM: Int32 = 0,
    pixelWidth: UInt32,
    pixelHeight: UInt32,
    refreshMhz: Int32 = 60_000,
    fractionalScale: Double = 1,
    name: String
) -> OutputState {
    var mode = DisplayMode()
    mode.pixelWidth = pixelWidth
    mode.pixelHeight = pixelHeight
    mode.refreshMhz = refreshMhz
    return OutputState(
        id: id, name: name, mode: mode, physicalWidthMM: physicalWidthMM,
        physicalHeightMM: physicalHeightMM, logicalX: x, logicalY: y,
        fractionalScale: fractionalScale)
}
