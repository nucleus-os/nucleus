import BitmeadowWindowClientWayland
import Testing

@testable import WindowClientRender

// The layout a surface's buffers take from its DMA-BUF feedback: rendered
// in on this device when the feedback names it, rendered here and copied
// into linear memory when it names only another GPU.

private let ownDevice: UInt64 = 0xA0
private let otherDevice: UInt64 = 0xB0
private let format: UInt32 = 0x3432_5241

private func tranche(
    _ device: UInt64, _ modifiers: [UInt64], scanout: Bool = false
) -> BitmeadowDesktopDmaBufTranche {
    BitmeadowDesktopDmaBufTranche(
        formats: modifiers.map { BitmeadowDesktopDmaBufFormat(format: format, modifier: $0) },
        targetDevice: device, isScanout: scanout)
}

private func layout(
    _ tranches: [BitmeadowDesktopDmaBufTranche], renderable: [UInt64] = [0x10, 0x11],
    copiesToLinear: Bool = true
) -> WaylandBufferPresenter.Layout? {
    WaylandBufferPresenter.layout(
        from: tranches, format: format, width: 64, height: 32,
        isOwnDevice: { $0 == ownDevice }, renderable: renderable, copiesToLinear: copiesToLinear)
}

/// Feedback for this device gives the modifiers of its preferred tranches
/// that the device renders in, the scanout tranche's first.
@Test func feedbackForThisDeviceIsRenderedInDirectly() {
    let chosen = layout([
        tranche(ownDevice, [0x11], scanout: true), tranche(ownDevice, [0x10, 0x11, 0x99]),
    ])
    #expect(chosen?.modifiers == [0x11, 0x10])
    #expect(chosen?.copiedFrom == nil)
}

/// Feedback that names only another GPU has frames render here and each
/// copied into linear memory that GPU samples.
@Test func feedbackForAnotherGPUIsCopiedIntoLinearMemory() {
    let chosen = layout([tranche(otherDevice, [0x20, WaylandBufferPresenter.linearModifier])])
    #expect(chosen?.modifiers == [WaylandBufferPresenter.linearModifier])
    #expect(chosen?.copiedFrom == [0x10, 0x11])
    #expect(chosen?.width == 64 && chosen?.height == 32)
}

/// Another GPU that samples no linear layout, or a device that cannot copy
/// into one, shares no layout with this client.
@Test func anotherGPUWithoutLinearSharesNothing() {
    #expect(layout([tranche(otherDevice, [0x20])]) == nil)
    #expect(
        layout(
            [tranche(otherDevice, [WaylandBufferPresenter.linearModifier])],
            copiesToLinear: false) == nil)
    // A scanout tranche alone does not say what the GPU samples.
    #expect(
        layout([tranche(otherDevice, [WaylandBufferPresenter.linearModifier], scanout: true)])
            == nil)
}
