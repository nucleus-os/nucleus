import Testing

@testable import CompositorRendererLinux

/// A session's display topology resolved from synthetic devices, one test
/// for each kind of machine the multi-GPU session plan names, with no DRM
/// hardware.
@Suite struct DisplayTopologyTests {
    struct Device: Sendable {
        let candidate: DrmDeviceCandidate
        var connectedDisplays: [String]?
    }

    static func gpu(
        card: Int, render: Int, pci: String, displays: [String]? = [], boot: Bool = false,
        seat: String? = "seat0"
    ) -> Device {
        Device(
            candidate: DrmDeviceCandidate(
                primaryPath: "/dev/dri/card\(card)", renderPath: "/dev/dri/renderD\(render)",
                pciAddress: pci, seat: seat, isBootVGA: boot),
            connectedDisplays: displays)
    }

    static func withoutGPU(
        card: Int, displays: [String]? = [], seat: String? = "seat0"
    ) -> Device {
        Device(
            candidate: DrmDeviceCandidate(primaryPath: "/dev/dri/card\(card)", seat: seat),
            connectedDisplays: displays)
    }

    static func resolve(
        _ candidates: [Device], seat: String = "seat0", displays: [Int] = [],
        render: Int? = nil
    ) -> Result<DisplayTopology, DisplayTopologyError> {
        selectDisplayDevices(
            from: candidates.map(\.candidate), seat: seat,
            displays: displays.map { "/dev/dri/card\($0)" },
            render: render.map { "/dev/dri/renderD\($0)" }
        ).map { selection in
            selection.resolve { path in
                candidates.first { $0.candidate.primaryPath == path }?.connectedDisplays
            }
        }
    }

    /// A GPU the session renders on and the devices it drives.
    struct Rendered: Equatable {
        var renderer: String
        var driven: [String]

        init(_ renderer: Int, driving cards: [Int]) {
            self.renderer = "/dev/dri/renderD\(renderer)"
            driven = cards.map { "/dev/dri/card\($0)" }
        }

        init(_ gpu: DisplayTopology.RenderingGPU) {
            renderer = gpu.renderPath
            driven = gpu.devices.map(\.primaryPath)
        }
    }

    /// The GPUs the session renders on, the primary GPU first.
    static func rendered(
        _ result: Result<DisplayTopology, DisplayTopologyError>
    ) throws -> [Rendered] {
        try result.get().gpus.map(Rendered.init)
    }

    static let integrated = gpu(
        card: 1, render: 128, pci: "0000:00:02.0", displays: ["eDP-1"], boot: true)
    static let discrete = gpu(card: 0, render: 129, pci: "0000:01:00.0")

    @Test func onlySelectedDevicesAreProbedAfterValidation() throws {
        let selection = try selectDisplayDevices(
            from: [Self.integrated.candidate, Self.discrete.candidate],
            seat: "seat0", displays: ["/dev/dri/card0"], render: nil
        ).get()
        #expect(selection.primaryPaths == ["/dev/dri/card0"])
        var probes: [String] = []
        let topology = selection.resolve { path in
            probes.append(path)
            return ["DP-1"]
        }
        #expect(probes == ["/dev/dri/card0"])
        #expect(topology.devices.first?.displays == ["DP-1"])
    }

    @Test func theIntegratedGPUDrivingEveryDisplayRendersEverything() throws {
        var integrated = Self.integrated
        integrated.connectedDisplays = ["eDP-1", "HDMI-A-1"]
        let topology = try Self.resolve([Self.discrete, integrated]).get()
        #expect(topology.devices.map(\.primaryPath) == ["/dev/dri/card1", "/dev/dri/card0"])
        let allOwnGPUs = topology.devices.allSatisfy(\.hasOwnGPU)
        #expect(allOwnGPUs)
        #expect(topology.copyingGPU == nil)
        // The discrete GPU drives no display, and stays idle.
        #expect(try Self.rendered(.success(topology)) == [Rendered(128, driving: [1])])
    }

    /// Each GPU that drives a display renders for it, the boot GPU first.
    @Test func everyGPUThatDrivesADisplayRendersForIt() throws {
        var discrete = Self.discrete
        discrete.connectedDisplays = ["HDMI-A-1"]
        #expect(
            try Self.rendered(Self.resolve([discrete, Self.integrated]))
                == [Rendered(128, driving: [1]), Rendered(129, driving: [0])])
    }

    /// A switch that moves the panel to the discrete GPU leaves the
    /// integrated GPU without a display, and the discrete GPU drives it.
    @Test func aSwitchedPanelIsDrivenByTheGPUItMovedTo() throws {
        var integrated = Self.integrated
        integrated.connectedDisplays = []
        var discrete = Self.discrete
        discrete.connectedDisplays = ["eDP-1"]
        #expect(
            try Self.rendered(Self.resolve([integrated, discrete]))
                == [Rendered(129, driving: [0])])
    }

    @Test func anExternalGPURendersForItsMonitor() throws {
        let external = Self.gpu(card: 2, render: 130, pci: "0000:3c:00.0", displays: ["DP-1"])
        #expect(
            try Self.rendered(Self.resolve([external, Self.discrete, Self.integrated]))
                == [Rendered(128, driving: [1]), Rendered(130, driving: [2])])
    }

    /// A dock copies from the boot GPU among those driving a display, which
    /// drives it beside its own panel, or from the GPU named to render for
    /// it, which may be one that only renders. The GPU a dock copies from
    /// renders for it.
    @Test func aDockCopiesFromTheBootGPUOrTheNamedOne() throws {
        let dock = Self.withoutGPU(card: 3, displays: ["DVI-I-1"])
        let devices = [Self.discrete, Self.integrated, dock]
        let topology = try Self.resolve(devices).get()
        #expect(topology.copyingGPU == "/dev/dri/renderD128")
        let copied = try #require(topology.devices.first { !$0.hasOwnGPU })
        #expect(copied.primaryPath == "/dev/dri/card3")
        #expect(copied.renderPath == "/dev/dri/renderD128")
        #expect(try Self.rendered(.success(topology)) == [Rendered(128, driving: [1, 3])])

        let named = try Self.resolve(devices, render: 129).get()
        #expect(named.copyingGPU == "/dev/dri/renderD129")
        #expect(
            try Self.rendered(.success(named))
                == [Rendered(128, driving: [1]), Rendered(129, driving: [0, 3])])
        let renderOnly = Device(
            candidate: DrmDeviceCandidate(
                renderPath: "/dev/dri/renderD131", pciAddress: "0000:05:00.0"))
        #expect(
            try Self.resolve(devices + [renderOnly], render: 131).get().copyingGPU
                == "/dev/dri/renderD131")
    }

    /// Without a boot GPU among those driving a display, the first by PCI
    /// address copies; with no GPU driving one, the boot GPU does, and the
    /// session drives a dock alone on the desk beside the boot GPU's own
    /// device.
    @Test func theCopyingGPUFallsBackInOrder() throws {
        let dock = Self.withoutGPU(card: 3, displays: ["DVI-I-1"])
        let first = Self.gpu(card: 4, render: 132, pci: "0000:0a:00.0", displays: ["DP-1"])
        let second = Self.gpu(card: 5, render: 133, pci: "0000:0b:00.0", displays: ["DP-2"])
        #expect(
            try Self.resolve([second, first, dock]).get().copyingGPU == "/dev/dri/renderD132")

        var integrated = Self.integrated
        integrated.connectedDisplays = []
        #expect(
            try Self.rendered(Self.resolve([Self.discrete, integrated, dock]))
                == [Rendered(128, driving: [1, 3])])
    }

    /// The device rule: a GPU renders only for the displays it drives.
    @Test func aGPUNamedToRenderForAnotherGPUsDisplayIsRefused() {
        let devices = [Self.discrete, Self.integrated]
        #expect(
            Self.resolve(devices, displays: [1], render: 129)
                == .failure(
                    .displayBelongsToAnotherGPU(
                        display: "/dev/dri/card1", gpu: "/dev/dri/renderD128",
                        render: "/dev/dri/renderD129")))
        // With no display device lacking a GPU, naming any GPU to render is
        // refused, its own displays' included.
        #expect(
            Self.resolve(devices, render: 129)
                == .failure(
                    .nothingToRenderFor(
                        render: "/dev/dri/renderD129",
                        displayGPUs: ["/dev/dri/renderD128", "/dev/dri/renderD129"])))
        #expect(
            Self.resolve(devices, displays: [1], render: 128)
                == .failure(
                    .nothingToRenderFor(
                        render: "/dev/dri/renderD128", displayGPUs: ["/dev/dri/renderD128"])))
        #expect(
            Self.resolve(devices, render: 200)
                == .failure(.notAGPURenderNode("/dev/dri/renderD200")))
    }

    /// A primary node that could not be read lists its device with unknown
    /// displays, and the session renders for a device whose displays it
    /// knows.
    @Test func anUnreadablePrimaryNodeListsItsDeviceWithoutDisplays() throws {
        var integrated = Self.integrated
        integrated.connectedDisplays = nil
        var discrete = Self.discrete
        discrete.connectedDisplays = ["HDMI-A-1"]
        let topology = try Self.resolve([integrated, discrete]).get()
        #expect(topology.devices.first?.displays == nil)
        #expect(try Self.rendered(.success(topology)) == [Rendered(129, driving: [0])])
    }

    /// Another seat's devices are not the session's, and naming one is
    /// refused, as is one udev has not yet given a seat.
    @Test func aDisplayDeviceOfAnotherSeatIsNotTheSessions() throws {
        let virtual = Self.withoutGPU(card: 2, displays: ["Virtual-1"], seat: "seat-bitmeadow-test")
        let pending = Self.withoutGPU(card: 3, displays: ["Virtual-1"], seat: nil)
        let devices = [Self.discrete, Self.integrated, virtual, pending]
        let topology = try Self.resolve(devices).get()
        #expect(topology.devices.map(\.primaryPath) == ["/dev/dri/card1", "/dev/dri/card0"])
        #expect(
            Self.resolve(devices, displays: [2])
                == .failure(
                    .displayDeviceOnAnotherSeat(
                        "/dev/dri/card2", seat: "seat-bitmeadow-test", session: "seat0")))
        #expect(
            Self.resolve(devices, displays: [3])
                == .failure(
                    .displayDeviceOnAnotherSeat("/dev/dri/card3", seat: "no seat", session: "seat0")
                ))
        #expect(Self.resolve(devices, seat: "seat1") == .failure(.noDisplayDevice(seat: "seat1")))
    }

    @Test func namedDisplayDevicesLimitTheSessionInTheirOrder() throws {
        var discrete = Self.discrete
        discrete.connectedDisplays = ["HDMI-A-1"]
        let devices = [discrete, Self.integrated]
        #expect(
            try Self.rendered(Self.resolve(devices, displays: [0, 1]))
                == [Rendered(129, driving: [0]), Rendered(128, driving: [1])])
        let limited = try Self.resolve(devices, displays: [0]).get()
        #expect(limited.devices.map(\.primaryPath) == ["/dev/dri/card0"])
        #expect(try Self.rendered(.success(limited)) == [Rendered(129, driving: [0])])

        #expect(
            Self.resolve(devices, displays: [1, 1])
                == .failure(.displayDeviceNamedTwice("/dev/dri/card1")))
        #expect(
            Self.resolve(devices, displays: [7]) == .failure(.notADisplayDevice("/dev/dri/card7")))
        #expect(
            selectDisplayDevices(
                from: devices.map(\.candidate), seat: "seat0", displays: ["/dev/dri/renderD128"],
                render: nil)
                == .failure(.notADisplayDevice("/dev/dri/renderD128")))
    }

    /// The KMS test tier's session: a vkms device on the test seat, which
    /// renders on the lane's GPU on another seat, named or found.
    @Test func theTestSeatsVirtualDisplayRendersOnTheNamedGPU() throws {
        let virtual = Self.withoutGPU(
            card: 2, displays: ["Virtual-1", "Virtual-2"], seat: "seat-bitmeadow-test")
        let display = Self.gpu(
            card: 1, render: 128, pci: "0000:01:00.0", displays: ["HDMI-A-1"], boot: true)
        let other = Self.gpu(card: 0, render: 129, pci: "0000:03:00.0")
        let devices = [other, virtual, display]
        for named in [[2], []] {
            let topology = try Self.resolve(
                devices, seat: "seat-bitmeadow-test", displays: named, render: 128
            ).get()
            #expect(topology.devices.map(\.primaryPath) == ["/dev/dri/card2"])
            #expect(topology.copyingGPU == "/dev/dri/renderD128")
            #expect(try Self.rendered(.success(topology)) == [Rendered(128, driving: [2])])
        }
        #expect(
            Self.resolve(devices, seat: "seat-bitmeadow-test", displays: [2])
                == .failure(.displayHasNoRenderNode("/dev/dri/card2")))
        // vkms's primary node is no GPU's render node.
        #expect(
            selectDisplayDevices(
                from: devices.map(\.candidate), seat: "seat-bitmeadow-test",
                displays: ["/dev/dri/card2"],
                render: "/dev/dri/card2")
                == .failure(.notAGPURenderNode("/dev/dri/card2")))
    }

    /// Two vkms devices on the test seat, as the KMS tier's session on two
    /// display devices has them: both copy from the lane's GPU, which drives
    /// both, named or found.
    @Test func twoVirtualDisplaysCopyFromOneGPU() throws {
        let first = Self.withoutGPU(card: 4, displays: ["Virtual-2"], seat: "seat-bitmeadow-test")
        let second = Self.withoutGPU(
            card: 3, displays: ["Virtual-3", "Virtual-4"], seat: "seat-bitmeadow-test")
        let gpu = Self.gpu(card: 1, render: 128, pci: "0000:01:00.0", displays: ["HDMI-A-1"])
        let devices = [gpu, first, second]
        #expect(
            try Self.rendered(
                Self.resolve(devices, seat: "seat-bitmeadow-test", displays: [4, 3], render: 128))
                == [Rendered(128, driving: [4, 3])])
        #expect(
            try Self.rendered(Self.resolve(devices, seat: "seat-bitmeadow-test", render: 128))
                == [Rendered(128, driving: [3, 4])])
    }
}
