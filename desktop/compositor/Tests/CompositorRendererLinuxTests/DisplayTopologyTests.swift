import Testing

@testable import CompositorRendererLinux

/// A session's display topology resolved from synthetic devices, one test
/// for each kind of machine the multi-GPU session plan names, with no DRM
/// hardware.
@Suite struct DisplayTopologyTests {
    static func gpu(
        card: Int, render: Int, pci: String, displays: [String]? = [], boot: Bool = false,
        seat: String? = "seat0"
    ) -> DrmDeviceCandidate {
        DrmDeviceCandidate(
            primaryPath: "/dev/dri/card\(card)", renderPath: "/dev/dri/renderD\(render)",
            pciAddress: pci, seat: seat, connectedDisplays: displays, isBootVGA: boot)
    }

    static func withoutGPU(
        card: Int, displays: [String]? = [], seat: String? = "seat0"
    ) -> DrmDeviceCandidate {
        DrmDeviceCandidate(
            primaryPath: "/dev/dri/card\(card)", seat: seat, connectedDisplays: displays)
    }

    static func resolve(
        _ candidates: [DrmDeviceCandidate], seat: String = "seat0", displays: [Int] = [],
        render: Int? = nil
    ) -> Result<DisplayTopology, DisplayTopologyError> {
        resolveDisplayTopology(
            from: candidates, seat: seat, displays: displays.map { "/dev/dri/card\($0)" },
            render: render.map { "/dev/dri/renderD\($0)" })
    }

    /// The driven devices and the GPU that renders for them, then each dark
    /// display as `connector@device`.
    struct Summary: Equatable {
        var driven: [String]
        var renderer: String
        var dark: [String]
    }

    static func summary(_ result: Result<DisplayTopology, DisplayTopologyError>) throws -> Summary {
        let topology = try result.get()
        return Summary(
            driven: topology.driven.map(\.primaryPath), renderer: topology.renderNode,
            dark: topology.dark.map { "\($0.connector)@\($0.device.primaryPath)" })
    }

    static let integrated = gpu(
        card: 1, render: 128, pci: "0000:00:02.0", displays: ["eDP-1"], boot: true)
    static let discrete = gpu(card: 0, render: 129, pci: "0000:01:00.0")

    @Test func theIntegratedGPUDrivingEveryDisplayRendersEverything() throws {
        var integrated = Self.integrated
        integrated.connectedDisplays = ["eDP-1", "HDMI-A-1"]
        let topology = try Self.resolve([Self.discrete, integrated]).get()
        #expect(topology.devices.map(\.primaryPath) == ["/dev/dri/card1", "/dev/dri/card0"])
        let allOwnGPUs = topology.devices.allSatisfy(\.hasOwnGPU)
        #expect(allOwnGPUs)
        #expect(topology.copyingGPU == nil)
        #expect(
            try Self.summary(.success(topology))
                == Summary(driven: ["/dev/dri/card1"], renderer: "/dev/dri/renderD128", dark: []))
    }

    /// Until each GPU renders for its own displays, the session drives the
    /// boot GPU's and names the port it leaves dark.
    @Test func aPortOnTheDiscreteGPUStaysDarkAndNamed() throws {
        var discrete = Self.discrete
        discrete.connectedDisplays = ["HDMI-A-1"]
        let topology = try Self.resolve([discrete, Self.integrated]).get()
        #expect(
            try Self.summary(.success(topology))
                == Summary(
                    driven: ["/dev/dri/card1"], renderer: "/dev/dri/renderD128",
                    dark: ["HDMI-A-1@/dev/dri/card0"]))
        let dark = try #require(topology.dark.first)
        #expect(dark.device.renderPath == "/dev/dri/renderD129")
        #expect(dark.device.pciAddress == "0000:01:00.0")
    }

    /// A switch that moves the panel to the discrete GPU leaves the
    /// integrated GPU without a display, and the discrete GPU drives it.
    @Test func aSwitchedPanelIsDrivenByTheGPUItMovedTo() throws {
        var integrated = Self.integrated
        integrated.connectedDisplays = []
        var discrete = Self.discrete
        discrete.connectedDisplays = ["eDP-1"]
        #expect(
            try Self.summary(Self.resolve([integrated, discrete]))
                == Summary(driven: ["/dev/dri/card0"], renderer: "/dev/dri/renderD129", dark: []))
    }

    @Test func anExternalGPUsMonitorStaysDarkAndNamed() throws {
        let external = Self.gpu(card: 2, render: 130, pci: "0000:3c:00.0", displays: ["DP-1"])
        #expect(
            try Self.summary(Self.resolve([external, Self.discrete, Self.integrated]))
                == Summary(
                    driven: ["/dev/dri/card1"], renderer: "/dev/dri/renderD128",
                    dark: ["DP-1@/dev/dri/card2"]))
    }

    /// A dock copies from the boot GPU among those driving a display, which
    /// drives it beside its own panel, or from the GPU named to render for
    /// it, which may be one that only renders. Until each GPU renders for
    /// its own displays, a dock that copies from a GPU the session does not
    /// render on stays dark.
    @Test func aDockCopiesFromTheBootGPUOrTheNamedOne() throws {
        let dock = Self.withoutGPU(card: 3, displays: ["DVI-I-1"])
        let devices = [Self.discrete, Self.integrated, dock]
        let topology = try Self.resolve(devices).get()
        #expect(topology.copyingGPU == "/dev/dri/renderD128")
        let copied = try #require(topology.devices.first { !$0.hasOwnGPU })
        #expect(copied.primaryPath == "/dev/dri/card3")
        #expect(copied.renderPath == "/dev/dri/renderD128")
        #expect(
            try Self.summary(.success(topology))
                == Summary(
                    driven: ["/dev/dri/card1", "/dev/dri/card3"],
                    renderer: "/dev/dri/renderD128", dark: []))

        let named = try Self.resolve(devices, render: 129).get()
        #expect(named.copyingGPU == "/dev/dri/renderD129")
        #expect(
            try Self.summary(.success(named))
                == Summary(
                    driven: ["/dev/dri/card1"], renderer: "/dev/dri/renderD128",
                    dark: ["DVI-I-1@/dev/dri/card3"]))
        let renderOnly = DrmDeviceCandidate(
            renderPath: "/dev/dri/renderD131", pciAddress: "0000:05:00.0")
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
            try Self.summary(Self.resolve([Self.discrete, integrated, dock]))
                == Summary(
                    driven: ["/dev/dri/card1", "/dev/dri/card3"],
                    renderer: "/dev/dri/renderD128", dark: []))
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
    /// displays, none of them dark, and the session drives a device whose
    /// displays it knows.
    @Test func anUnreadablePrimaryNodeListsItsDeviceWithoutDisplays() throws {
        var integrated = Self.integrated
        integrated.connectedDisplays = nil
        var discrete = Self.discrete
        discrete.connectedDisplays = ["HDMI-A-1"]
        let topology = try Self.resolve([integrated, discrete]).get()
        #expect(topology.devices.first?.displays == nil)
        #expect(
            try Self.summary(.success(topology))
                == Summary(driven: ["/dev/dri/card0"], renderer: "/dev/dri/renderD129", dark: []))
    }

    /// Another seat's devices are not the session's, and naming one is
    /// refused, as is one udev has not yet given a seat.
    @Test func aDisplayDeviceOfAnotherSeatIsNotTheSessions() throws {
        let virtual = Self.withoutGPU(card: 2, displays: ["Virtual-1"], seat: "seat-nucleus-test")
        let pending = Self.withoutGPU(card: 3, displays: ["Virtual-1"], seat: nil)
        let devices = [Self.discrete, Self.integrated, virtual, pending]
        let topology = try Self.resolve(devices).get()
        #expect(topology.devices.map(\.primaryPath) == ["/dev/dri/card1", "/dev/dri/card0"])
        #expect(
            Self.resolve(devices, displays: [2])
                == .failure(
                    .displayDeviceOnAnotherSeat(
                        "/dev/dri/card2", seat: "seat-nucleus-test", session: "seat0")))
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
            try Self.summary(Self.resolve(devices, displays: [0, 1]))
                == Summary(
                    driven: ["/dev/dri/card0"], renderer: "/dev/dri/renderD129",
                    dark: ["eDP-1@/dev/dri/card1"]))
        let limited = try Self.resolve(devices, displays: [0]).get()
        #expect(limited.devices.map(\.primaryPath) == ["/dev/dri/card0"])
        #expect(limited.dark.isEmpty)

        #expect(
            Self.resolve(devices, displays: [1, 1])
                == .failure(.displayDeviceNamedTwice("/dev/dri/card1")))
        #expect(
            Self.resolve(devices, displays: [7]) == .failure(.notADisplayDevice("/dev/dri/card7")))
        #expect(
            resolveDisplayTopology(
                from: devices, seat: "seat0", displays: ["/dev/dri/renderD128"], render: nil)
                == .failure(.notADisplayDevice("/dev/dri/renderD128")))
    }

    /// The KMS test tier's session: a vkms device on the test seat, which
    /// renders on the lane's GPU on another seat, named or found.
    @Test func theTestSeatsVirtualDisplayRendersOnTheNamedGPU() throws {
        let virtual = Self.withoutGPU(
            card: 2, displays: ["Virtual-1", "Virtual-2"], seat: "seat-nucleus-test")
        let display = Self.gpu(
            card: 1, render: 128, pci: "0000:01:00.0", displays: ["HDMI-A-1"], boot: true)
        let other = Self.gpu(card: 0, render: 129, pci: "0000:03:00.0")
        let devices = [other, virtual, display]
        let expected = Summary(
            driven: ["/dev/dri/card2"], renderer: "/dev/dri/renderD128", dark: [])
        for named in [[2], []] {
            let topology = try Self.resolve(
                devices, seat: "seat-nucleus-test", displays: named, render: 128
            ).get()
            #expect(topology.devices.map(\.primaryPath) == ["/dev/dri/card2"])
            #expect(topology.copyingGPU == "/dev/dri/renderD128")
            #expect(try Self.summary(.success(topology)) == expected)
        }
        #expect(
            Self.resolve(devices, seat: "seat-nucleus-test", displays: [2])
                == .failure(.displayHasNoRenderNode("/dev/dri/card2")))
        // vkms's primary node is no GPU's render node.
        #expect(
            resolveDisplayTopology(
                from: devices, seat: "seat-nucleus-test", displays: ["/dev/dri/card2"],
                render: "/dev/dri/card2")
                == .failure(.notAGPURenderNode("/dev/dri/card2")))
    }

    /// Two vkms devices on the test seat, as the KMS tier's session on two
    /// display devices has them: both copy from the lane's GPU, which drives
    /// both, named or found.
    @Test func twoVirtualDisplaysCopyFromOneGPU() throws {
        let first = Self.withoutGPU(card: 4, displays: ["Virtual-2"], seat: "seat-nucleus-test")
        let second = Self.withoutGPU(
            card: 3, displays: ["Virtual-3", "Virtual-4"], seat: "seat-nucleus-test")
        let gpu = Self.gpu(card: 1, render: 128, pci: "0000:01:00.0", displays: ["HDMI-A-1"])
        let devices = [gpu, first, second]
        #expect(
            try Self.summary(
                Self.resolve(devices, seat: "seat-nucleus-test", displays: [4, 3], render: 128))
                == Summary(
                    driven: ["/dev/dri/card4", "/dev/dri/card3"],
                    renderer: "/dev/dri/renderD128", dark: []))
        #expect(
            try Self.summary(Self.resolve(devices, seat: "seat-nucleus-test", render: 128))
                == Summary(
                    driven: ["/dev/dri/card3", "/dev/dri/card4"],
                    renderer: "/dev/dri/renderD128", dark: []))
    }
}
