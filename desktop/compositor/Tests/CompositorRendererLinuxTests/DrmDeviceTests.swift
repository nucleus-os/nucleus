import CompositorDrmC
import Testing

@testable import CompositorRendererLinux
@testable import Renderer

// Device selection's fail-closed rule, tested with synthetic candidates (no DRM
// hardware). The fixture's best-effort real `drmGetDevices2` enumeration +
// ownership exercise (which asserted nothing on a host without /dev/dri) is
// dropped.
@Suite struct DrmDeviceTests {
    static func candidate(
        _ render: String, vendor: UInt16 = 0x1002, primary: String? = nil,
        connectedDisplays: Int? = nil, bootVGA: Bool = false
    ) -> DrmDeviceCandidate {
        DrmDeviceCandidate(
            renderPath: render,
            primaryPath: primary,
            vendorId: vendor,
            deviceId: 0x1234,
            pciDomain: 0,
            pciBus: 1,
            pciDev: 0,
            pciFunc: 0,
            connectedDisplayCount: connectedDisplays,
            isBootVGA: bootVGA)
    }

    static func expectSelected(
        _ result: Result<DrmDeviceCandidate, DrmSelectionError>, _ render: String
    ) -> Bool {
        if case .success(let c) = result, c.renderPath == render { return true }
        return false
    }

    static func expectError(
        _ result: Result<DrmDeviceCandidate, DrmSelectionError>, _ err: DrmSelectionError
    ) -> Bool {
        if case .failure(let e) = result, e == err { return true }
        return false
    }

    @Test func selectionPolicy() {
        let card0 = Self.candidate("/dev/dri/renderD128", primary: "/dev/dri/card0")
        let card1 = Self.candidate("/dev/dri/renderD129", vendor: 0x10de, primary: "/dev/dri/card1")

        // Exactly one candidate → selected.
        #expect(
            Self.expectSelected(selectDrmDevice(from: [card0]), "/dev/dri/renderD128"),
            "single-candidate-selected")

        // No candidates → noCandidate.
        #expect(
            Self.expectError(selectDrmDevice(from: []), .noCandidate),
            "empty-no-candidate")

        // Two candidates, no override → fail closed as ambiguous.
        #expect(
            Self.expectError(selectDrmDevice(from: [card0, card1]), .ambiguousCandidate(count: 2)),
            "ambiguous-fail-closed")

        let displayGPU = Self.candidate(
            "/dev/dri/renderD129", primary: "/dev/dri/card1", connectedDisplays: 2)
        #expect(
            Self.expectSelected(selectDrmDevice(from: [card0, displayGPU]), "/dev/dri/renderD129"),
            "unique-connected-display-gpu-selected")

        let disconnectedBootGPU = Self.candidate(
            "/dev/dri/renderD128", primary: "/dev/dri/card0", connectedDisplays: 0, bootVGA: true)
        #expect(
            Self.expectSelected(
                selectDrmDevice(from: [disconnectedBootGPU, card1]), "/dev/dri/renderD128"),
            "boot-vga-fallback-selected")

        let connectedBootGPU = Self.candidate(
            "/dev/dri/renderD128", primary: "/dev/dri/card0", connectedDisplays: 1, bootVGA: true)
        let connectedOtherGPU = Self.candidate(
            "/dev/dri/renderD129", primary: "/dev/dri/card1", connectedDisplays: 1)
        #expect(
            Self.expectSelected(
                selectDrmDevice(from: [connectedBootGPU, connectedOtherGPU]), "/dev/dri/renderD128"),
            "boot-vga-breaks-multiple-connected-gpu-tie")

        // PCI address formatting parity (DDDD:BB:DD.F).
        #expect(card0.pciAddress == "0000:01:00.0", "pci-address-format")
    }

    @Test func namedDevicesResolveToADisplayAndARenderNode() {
        let gpu0 = Self.candidate("/dev/dri/renderD128", primary: "/dev/dri/card1")
        let gpu1 = Self.candidate("/dev/dri/renderD129", primary: "/dev/dri/card2")
        let gpus = [gpu0, gpu1]
        func resolved(_ display: String?, _ render: String?) -> DrmDiscovery? {
            if case .success(let devices) = resolveDrmDevices(
                from: gpus, display: display, render: render)
            {
                return devices
            }
            return nil
        }
        func failure(_ display: String?, _ render: String?) -> DrmSelectionError? {
            if case .failure(let error) = resolveDrmDevices(
                from: gpus, display: display, render: render)
            {
                return error
            }
            return nil
        }

        // A named GPU displays and renders.
        #expect(
            resolved(nil, "/dev/dri/renderD129")
                == DrmDiscovery(primaryPath: "/dev/dri/card2", renderPath: "/dev/dri/renderD129"))
        #expect(
            resolved("/dev/dri/card1", nil)
                == DrmDiscovery(primaryPath: "/dev/dri/card1", renderPath: "/dev/dri/renderD128"))
        // A virtual display renders on the named GPU.
        #expect(
            resolved("/dev/dri/card0", "/dev/dri/renderD128")
                == DrmDiscovery(primaryPath: "/dev/dri/card0", renderPath: "/dev/dri/renderD128"))
        // A display device with no GPU of its own needs one named.
        #expect(failure("/dev/dri/card0", nil) == .displayHasNoRenderNode("/dev/dri/card0"))
        // A render node that is no GPU's is refused, not replaced by another.
        #expect(failure(nil, "/dev/dri/renderD200") == .notAGPURenderNode("/dev/dri/renderD200"))
        #expect(
            failure("/dev/dri/card0", "/dev/dri/renderD200")
                == .notAGPURenderNode("/dev/dri/renderD200"))
        // Nothing named, two GPUs and no display to tell them apart.
        #expect(failure(nil, nil) == .ambiguousCandidate(count: 2))
        // A GPU without a primary node cannot display.
        let headless = Self.candidate("/dev/dri/renderD130")
        #expect(
            resolveDrmDevices(from: [headless], display: nil, render: nil)
                == .failure(.noPrimaryNode(render: "/dev/dri/renderD130")))
    }

    /// A GPU renders only for the displays it drives, or for a display device
    /// with no GPU: naming one GPU to render for another's display fails
    /// before anything opens, naming the GPU that drives it.
    @Test func aGPURendersOnlyForTheDisplaysItDrives() {
        let display = Self.candidate(
            "/dev/dri/renderD128", primary: "/dev/dri/card1", connectedDisplays: 1)
        let other = Self.candidate(
            "/dev/dri/renderD129", primary: "/dev/dri/card2", connectedDisplays: 0)
        let gpus = [display, other]

        #expect(
            resolveDrmDevices(from: gpus, display: "/dev/dri/card1", render: "/dev/dri/renderD129")
                == .failure(
                    .displayBelongsToAnotherGPU(
                        display: "/dev/dri/card1", gpu: "/dev/dri/renderD128",
                        render: "/dev/dri/renderD129")))
        #expect(
            resolveDrmDevices(from: gpus, display: nil, render: "/dev/dri/renderD129")
                == .failure(
                    .renderGPUDrivesNoDisplay(
                        render: "/dev/dri/renderD129", displayGPUs: ["/dev/dri/renderD128"])))

        // The GPU that drives the display, named either way, does both.
        let own = DrmDiscovery(primaryPath: "/dev/dri/card1", renderPath: "/dev/dri/renderD128")
        #expect(
            resolveDrmDevices(from: gpus, display: "/dev/dri/card1", render: "/dev/dri/renderD128")
                == .success(own))
        #expect(
            resolveDrmDevices(from: gpus, display: nil, render: "/dev/dri/renderD128")
                == .success(own))
        #expect(resolveDrmDevices(from: gpus, display: nil, render: nil) == .success(own))

        // A display device with no GPU of its own, such as vkms, takes the
        // frames of whichever GPU is named.
        #expect(
            resolveDrmDevices(from: gpus, display: "/dev/dri/card0", render: "/dev/dri/renderD129")
                == .success(
                    DrmDiscovery(primaryPath: "/dev/dri/card0", renderPath: "/dev/dri/renderD129")))

        // With no display connected anywhere, as before one is plugged in, any
        // GPU may be named.
        let dark = [
            display, Self.candidate("/dev/dri/renderD129", primary: "/dev/dri/card2"),
        ].map { candidate in
            var candidate = candidate
            candidate.connectedDisplayCount = 0
            return candidate
        }
        #expect(
            resolveDrmDevices(from: dark, display: nil, render: "/dev/dri/renderD129")
                == .success(
                    DrmDiscovery(primaryPath: "/dev/dri/card2", renderPath: "/dev/dri/renderD129")))
    }
}
