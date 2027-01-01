import BitmeadowGraphics
// wp_color_manager_v1 on the router, driven over the wire: what the manager
// advertises, how image descriptions are made and refused, how a surface's
// description latches with its commit, and how outputs and surfaces report
// the descriptions they prefer.

import Glibc
import CompositorServer
import CompositorWindowScene
import Layers
import Renderer
import Testing
import WaylandProtocolTypes
import WaylandServer
import WaylandServerDispatch
import WaylandTestSupport

@testable import CompositorWaylandRuntime

@MainActor @Suite(.serialized)
struct ColorManagementTests {
    private let graph = WaylandTestGraph()

    private let renderer = RenderServiceSpy()

    // MARK: - Wire helpers

    private typealias Globals = [(name: UInt32, interface: String, version: UInt32)]

    private func runtime() throws -> WaylandRouterRuntime {
        graph.server.renderService = renderer
        graph.server.renderDevices = [0: RenderServiceSpy.deviceFacts]
        let author = WindowSceneAuthor(commitSinkFactory: { InMemoryCommitSink() })
        return try #require(graph.routerRuntime(author: author))
    }

    private func bind(
        _ b: inout WireBuilder, _ iface: String, _ id: UInt32, _ globals: Globals,
        version: UInt32? = nil
    ) throws {
        let g = try #require(globals.first { $0.interface == iface }, "\(iface) not advertised")
        b.request(object: 2, opcode: WlRegistryRequestOpcode.bind) {
            $0.uint(g.name)
            $0.string(iface)
            $0.uint(version ?? g.version)
            $0.newId(id)
        }
    }

    /// The protocol error a client was disconnected with: object and code.
    private func protocolError(_ events: [WireMessage]) -> (object: UInt32, code: UInt32)? {
        WireMessage.first(events, object: 1, event: WlDisplayEventOpcode.error)
            .map { ($0.u32(0), $0.u32(4)) }
    }

    /// The identity a description announced with ready2, or nil if it failed.
    private func readyIdentity(_ events: [WireMessage], _ id: UInt32) -> UInt64? {
        WireMessage.first(events, object: id, event: WpImageDescriptionV1EventOpcode.ready2)
            .map { UInt64($0.u32(0)) << 32 | UInt64($0.u32(4)) }
    }

    private func failureCause(_ events: [WireMessage], _ id: UInt32) -> UInt32? {
        WireMessage.first(events, object: id, event: WpImageDescriptionV1EventOpcode.failed)
            .map { $0.u32(0) }
    }

    private func memfd(_ bytes: [UInt8]) throws -> OwnedTestFD {
        let fd = unsafe memfd_create("bitmeadow-color-test", 0)
        guard fd >= 0 else { throw WaylandWireError.systemCall("memfd_create", errno) }
        let written = bytes.withUnsafeBytes { unsafe write(fd, $0.baseAddress, $0.count) }
        guard written == bytes.count else { throw WaylandWireError.systemCall("write", errno) }
        return OwnedTestFD(fd)
    }

    /// A version 4 matrix/TRC display profile with sRGB's D50 colorants and
    /// a pure power curve, in the shape every ICC parser reads.
    private static func displayProfile(gamma: Double = 2.2, deviceClass: String = "mntr") -> [UInt8]
    {
        func be32(_ v: UInt32) -> [UInt8] {
            [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: v >> $0) }
        }
        func s15(_ v: Double) -> [UInt8] { be32(UInt32(bitPattern: Int32((v * 65536).rounded()))) }
        func xyz(_ x: Double, _ y: Double, _ z: Double) -> [UInt8] {
            Array("XYZ ".utf8) + be32(0) + s15(x) + s15(y) + s15(z)
        }
        let gammaFixed = UInt16((gamma * 256).rounded())
        let curve =
            Array("curv".utf8) + be32(0) + be32(1)
            + [UInt8(gammaFixed >> 8), UInt8(gammaFixed & 0xff), 0, 0]
        let tags: [(String, [UInt8])] = [
            ("rXYZ", xyz(0.4361, 0.2225, 0.0139)),
            ("gXYZ", xyz(0.3851, 0.7169, 0.0971)),
            ("bXYZ", xyz(0.1431, 0.0606, 0.7141)),
            ("wtpt", xyz(0.9642, 1.0, 0.8249)),
            ("rTRC", curve), ("gTRC", curve), ("bTRC", curve),
        ]
        var table = be32(UInt32(tags.count))
        var data: [UInt8] = []
        var offset = 128 + 4 + 12 * tags.count
        for (signature, payload) in tags {
            table += Array(signature.utf8) + be32(UInt32(offset)) + be32(UInt32(payload.count))
            data += payload
            offset += payload.count
        }
        var header = [UInt8](repeating: 0, count: 128)
        header.replaceSubrange(0..<4, with: be32(UInt32(offset)))
        header[8] = 4
        header[9] = 0x20
        header.replaceSubrange(12..<16, with: Array(deviceClass.utf8))
        header.replaceSubrange(16..<20, with: Array("RGB ".utf8))
        header.replaceSubrange(20..<24, with: Array("XYZ ".utf8))
        header.replaceSubrange(36..<40, with: Array("acsp".utf8))
        header.replaceSubrange(68..<80, with: s15(0.9642) + s15(1.0) + s15(0.8249))
        return header + table + data
    }

    // MARK: - Manager

    @Test func managerAdvertisesWhatTheRendererConverts() throws {
        let runtime = try runtime()
        for version: UInt32 in [1, UInt32(WpColorManagerV1Server.maximumVersion)] {
            let client = try #require(WaylandTestClient(display: runtime.router.display))
            var b = WireBuilder()
            try bind(&b, "wp_color_manager_v1", 3, client.globals(), version: version)
            #expect(client.send(b))
            client.pump()
            let events = client.drainEvents().filter { $0.objectId == 3 }

            func values(_ opcode: WpColorManagerV1EventOpcode) -> Set<UInt32> {
                Set(events.filter { $0.opcode == opcode.rawValue }.map { $0.u32(0) })
            }
            let transfers = values(.supportedTfNamed)
            #expect(
                transfers
                    == Set(supportedTransferFunctions(version: Int32(version)).map(\.rawValue)))
            #expect(!transfers.contains(WpColorManagerV1TransferFunction.log100.rawValue))
            #expect(!transfers.contains(WpColorManagerV1TransferFunction.log316.rawValue))
            #expect(
                transfers.contains(WpColorManagerV1TransferFunction.compoundPower24.rawValue)
                    == (version >= 2))
            let primaries = values(.supportedPrimariesNamed)
            #expect(primaries.contains(WpColorManagerV1Primaries.displayP3.rawValue))
            #expect(!primaries.contains(WpColorManagerV1Primaries.cie1931Xyz.rawValue))
            #expect(
                values(.supportedIntent)
                    == [
                        WpColorManagerV1RenderIntent.perceptual.rawValue,
                        WpColorManagerV1RenderIntent.relative.rawValue,
                    ])
            #expect(values(.supportedFeature).contains(WpColorManagerV1Feature.parametric.rawValue))
            #expect(events.last?.opcode == WpColorManagerV1EventOpcode.done.rawValue)
            client.destroy()
        }
    }

    // MARK: - Surfaces

    @Test func aSurfacesDescriptionLatchesWithItsCommit() throws {
        let runtime = try runtime()
        let client = try #require(WaylandTestClient(display: runtime.router.display))
        let globals = client.globals()
        let (compositor, manager, surface, colorSurface, creator, description) =
            (UInt32(3), UInt32(4), UInt32(5), UInt32(6), UInt32(7), UInt32(8))
        var b = WireBuilder()
        try bind(&b, "wl_compositor", compositor, globals)
        try bind(&b, "wp_color_manager_v1", manager, globals)
        b.request(object: compositor, opcode: WlCompositorRequestOpcode.createSurface) {
            $0.newId(surface)
        }
        b.request(object: manager, opcode: WpColorManagerV1RequestOpcode.getSurface) {
            $0.newId(colorSurface)
            $0.object(surface)
        }
        b.request(object: manager, opcode: WpColorManagerV1RequestOpcode.createParametricCreator) {
            $0.newId(creator)
        }
        b.request(
            object: creator, opcode: WpImageDescriptionCreatorParamsV1RequestOpcode.setTfNamed
        ) {
            $0.uint(WpColorManagerV1TransferFunction.compoundPower24.rawValue)
        }
        b.request(
            object: creator,
            opcode: WpImageDescriptionCreatorParamsV1RequestOpcode.setPrimariesNamed
        ) {
            $0.uint(WpColorManagerV1Primaries.displayP3.rawValue)
        }
        b.request(object: creator, opcode: WpImageDescriptionCreatorParamsV1RequestOpcode.create) {
            $0.newId(description)
        }
        b.request(
            object: colorSurface,
            opcode: WpColorManagementSurfaceV1RequestOpcode.setImageDescription
        ) {
            $0.object(description)
            $0.uint(WpColorManagerV1RenderIntent.perceptual.rawValue)
        }
        #expect(client.send(b))
        client.pump()
        let events = client.drainEvents()
        #expect(protocolError(events) == nil)
        #expect(readyIdentity(events, description) != nil)

        let server = try #require(
            runtime.compositor.liveSurfaceIDs.lazy.compactMap { runtime.compositor.surface(id: $0) }
                .first { $0.protocolResource?.objectID == surface })
        // Pending until the commit.
        #expect(server.aux.color == nil)

        var commit = WireBuilder()
        commit.request(object: surface, opcode: WlSurfaceRequestOpcode.commit) { _ in }
        #expect(client.send(commit))
        client.pump()
        #expect(
            server.aux.color?.space
                == .parametric(primaries: .displayP3, transfer: .curve(.sRGB)))

        var unset = WireBuilder()
        unset.request(
            object: colorSurface,
            opcode: WpColorManagementSurfaceV1RequestOpcode.unsetImageDescription
        ) { _ in }
        unset.request(object: surface, opcode: WlSurfaceRequestOpcode.commit) { _ in }
        #expect(client.send(unset))
        client.pump()
        #expect(server.aux.color == nil)
    }

    /// The renderer learns how bright HDR content gets against its white from
    /// the content's light level or its mastering display, whichever is lower.
    @Test(
        arguments: [
            (mastering: 1000, content: 600, peak: 600), (1000, nil, 1000), (nil, 400, 400),
            (400, 1000, 400), (nil, nil, nil),
        ] as [(mastering: UInt32?, content: UInt32?, peak: Float?)])
    func aDescriptionsPeakIsWhatItsClientDeclared(
        mastering: UInt32?, content: UInt32?, peak: Float?
    ) throws {
        let runtime = try runtime()
        let client = try #require(WaylandTestClient(display: runtime.router.display))
        let globals = client.globals()
        let (compositor, manager, surface, colorSurface, creator, description) =
            (UInt32(3), UInt32(4), UInt32(5), UInt32(6), UInt32(7), UInt32(8))
        var b = WireBuilder()
        try bind(&b, "wl_compositor", compositor, globals)
        try bind(&b, "wp_color_manager_v1", manager, globals)
        b.request(object: compositor, opcode: WlCompositorRequestOpcode.createSurface) {
            $0.newId(surface)
        }
        b.request(object: manager, opcode: WpColorManagerV1RequestOpcode.getSurface) {
            $0.newId(colorSurface)
            $0.object(surface)
        }
        b.request(object: manager, opcode: WpColorManagerV1RequestOpcode.createParametricCreator) {
            $0.newId(creator)
        }
        var values: [(WpImageDescriptionCreatorParamsV1RequestOpcode, [UInt32])] = [
            (.setTfNamed, [WpColorManagerV1TransferFunction.st2084Pq.rawValue]),
            (.setPrimariesNamed, [WpColorManagerV1Primaries.bt2020.rawValue]),
        ]
        if let mastering { values.append((.setMasteringLuminance, [50, mastering])) }
        if let content { values.append((.setMaxCll, [content])) }
        for (opcode, words) in values {
            b.request(object: creator, opcode: opcode) { for word in words { $0.uint(word) } }
        }
        b.request(object: creator, opcode: WpImageDescriptionCreatorParamsV1RequestOpcode.create) {
            $0.newId(description)
        }
        b.request(
            object: colorSurface,
            opcode: WpColorManagementSurfaceV1RequestOpcode.setImageDescription
        ) {
            $0.object(description)
            $0.uint(WpColorManagerV1RenderIntent.perceptual.rawValue)
        }
        b.request(object: surface, opcode: WlSurfaceRequestOpcode.commit) { _ in }
        #expect(client.send(b))
        client.pump()
        #expect(protocolError(client.drainEvents()) == nil)
        let server = try #require(
            runtime.compositor.liveSurfaceIDs.lazy.compactMap { runtime.compositor.surface(id: $0) }
                .first { $0.protocolResource?.objectID == surface })
        let color = try #require(server.aux.color)
        #expect(
            color.space
                == .parametric(
                    primaries: .bt2020, transfer: .perceptualQuantizer(referenceWhite: 203)))
        #expect(color.peak == peak.map { Float(Double($0) / 203) })
    }

    /// A description is immutable: destroying the object a client set it
    /// with, or its color object, changes nothing already latched, and the
    /// color object's destruction unsets the description from the next
    /// commit.
    @Test func descriptionsOutliveTheirObjects() throws {
        let runtime = try runtime()
        let client = try #require(WaylandTestClient(display: runtime.router.display))
        let globals = client.globals()
        let (compositor, manager, surface, colorSurface, description) =
            (UInt32(3), UInt32(4), UInt32(5), UInt32(6), UInt32(7))
        var b = WireBuilder()
        try bind(&b, "wl_compositor", compositor, globals)
        try bind(&b, "wp_color_manager_v1", manager, globals)
        b.request(object: compositor, opcode: WlCompositorRequestOpcode.createSurface) {
            $0.newId(surface)
        }
        b.request(object: manager, opcode: WpColorManagerV1RequestOpcode.getSurface) {
            $0.newId(colorSurface)
            $0.object(surface)
        }
        b.request(object: manager, opcode: WpColorManagerV1RequestOpcode.createWindowsBt2100) {
            $0.newId(description)
        }
        b.request(
            object: colorSurface,
            opcode: WpColorManagementSurfaceV1RequestOpcode.setImageDescription
        ) {
            $0.object(description)
            $0.uint(WpColorManagerV1RenderIntent.perceptual.rawValue)
        }
        b.request(object: description, opcode: WpImageDescriptionV1RequestOpcode.destroy) { _ in }
        b.request(object: surface, opcode: WlSurfaceRequestOpcode.commit) { _ in }
        #expect(client.send(b))
        client.pump()
        #expect(protocolError(client.drainEvents()) == nil)
        let server = try #require(
            runtime.compositor.liveSurfaceIDs.lazy.compactMap { runtime.compositor.surface(id: $0) }
                .first { $0.protocolResource?.objectID == surface })
        let bt2100 = SurfaceColorSpace.parametric(
            primaries: .bt2020, transfer: .perceptualQuantizer(referenceWhite: 203))
        #expect(server.aux.color?.space == bt2100)

        var destroy = WireBuilder()
        destroy.request(
            object: colorSurface, opcode: WpColorManagementSurfaceV1RequestOpcode.destroy
        ) { _ in }
        #expect(client.send(destroy))
        client.pump()
        #expect(server.aux.color?.space == bt2100)
        var commit = WireBuilder()
        commit.request(object: surface, opcode: WlSurfaceRequestOpcode.commit) { _ in }
        #expect(client.send(commit))
        client.pump()
        #expect(server.aux.color == nil)
        #expect(protocolError(client.drainEvents()) == nil)
    }

    /// Each misuse of a surface's color object disconnects the client with
    /// the error the protocol names for it.
    @Test func surfacesRefuseMisuse() throws {
        let runtime = try runtime()
        enum Misuse: CaseIterable { case secondObject, failedDescription, unsupportedIntent }
        for misuse in Misuse.allCases {
            let client = try #require(WaylandTestClient(display: runtime.router.display))
            let globals = client.globals()
            var b = WireBuilder()
            try bind(&b, "wl_compositor", 3, globals)
            try bind(&b, "wp_color_manager_v1", 4, globals)
            b.request(object: 3, opcode: WlCompositorRequestOpcode.createSurface) { $0.newId(5) }
            b.request(object: 4, opcode: WpColorManagerV1RequestOpcode.getSurface) {
                $0.newId(6)
                $0.object(5)
            }
            let expected: (object: UInt32, code: UInt32)
            switch misuse {
            case .secondObject:
                b.request(object: 4, opcode: WpColorManagerV1RequestOpcode.getSurface) {
                    $0.newId(7)
                    $0.object(5)
                }
                expected = (4, WpColorManagerV1Error.surfaceExists.rawValue)
            case .failedDescription:
                b.request(object: 4, opcode: WpColorManagerV1RequestOpcode.createIccCreator) {
                    $0.newId(7)
                }
                b.request(object: 7, opcode: WpImageDescriptionCreatorIccV1RequestOpcode.setIccFile)
                {
                    $0.uint(0)
                    $0.uint(128)
                }
                b.request(object: 7, opcode: WpImageDescriptionCreatorIccV1RequestOpcode.create) {
                    $0.newId(8)
                }
                b.request(
                    object: 6, opcode: WpColorManagementSurfaceV1RequestOpcode.setImageDescription
                ) {
                    $0.object(8)
                    $0.uint(WpColorManagerV1RenderIntent.perceptual.rawValue)
                }
                expected = (6, WpColorManagementSurfaceV1Error.imageDescription.rawValue)
            case .unsupportedIntent:
                b.request(object: 4, opcode: WpColorManagerV1RequestOpcode.createWindowsScrgb) {
                    $0.newId(7)
                }
                b.request(
                    object: 6, opcode: WpColorManagementSurfaceV1RequestOpcode.setImageDescription
                ) {
                    $0.object(7)
                    $0.uint(WpColorManagerV1RenderIntent.saturation.rawValue)
                }
                expected = (6, WpColorManagementSurfaceV1Error.renderIntent.rawValue)
            }
            if misuse == .failedDescription {
                // 128 bytes of zeros: no ICC profile.
                try client.send(b, fds: memfd([UInt8](repeating: 0, count: 128)))
            } else {
                #expect(client.send(b))
            }
            client.pump()
            let error = protocolError(client.drainEvents())
            #expect(error?.object == expected.object, "\(misuse)")
            #expect(error?.code == expected.code, "\(misuse)")
            client.destroy()
        }
    }

    // MARK: - Creators

    /// Each misuse of a parametric creator disconnects the client with the
    /// error the protocol names for it.
    @Test func parametricCreatorsRefuseMisuse() throws {
        let runtime = try runtime()
        typealias Request = (WpImageDescriptionCreatorParamsV1RequestOpcode, [UInt32])
        let tf = WpImageDescriptionCreatorParamsV1RequestOpcode.setTfNamed
        let primaries = WpImageDescriptionCreatorParamsV1RequestOpcode.setPrimariesNamed
        let srgb = WpColorManagerV1TransferFunction.compoundPower24.rawValue
        let p3 = WpColorManagerV1Primaries.displayP3.rawValue
        let cases: [(String, [Request], WpImageDescriptionCreatorParamsV1Error)] = [
            ("transfer set twice", [(tf, [srgb]), (tf, [srgb])], .alreadySet),
            ("primaries set twice", [(primaries, [p3]), (primaries, [p3])], .alreadySet),
            (
                "log transfer", [(tf, [WpColorManagerV1TransferFunction.log100.rawValue])],
                .invalidTf
            ),
            ("power below one", [(.setTfPower, [5000])], .invalidTf),
            (
                "XYZ primaries", [(primaries, [WpColorManagerV1Primaries.cie1931Xyz.rawValue])],
                .invalidPrimariesNamed
            ),
            ("maximum at the minimum", [(.setLuminances, [800_000, 80, 80])], .invalidLuminance),
            (
                "max_fall above max_cll",
                [
                    (tf, [srgb]), (primaries, [p3]), (.setMaxCll, [100]), (.setMaxFall, [200]),
                    (.create, [5]),
                ], .invalidLuminance
            ),
            ("no primaries", [(tf, [srgb]), (.create, [5])], .incompleteSet),
        ]
        for (name, requests, error) in cases {
            let client = try #require(WaylandTestClient(display: runtime.router.display))
            var b = WireBuilder()
            try bind(&b, "wp_color_manager_v1", 3, client.globals())
            b.request(object: 3, opcode: WpColorManagerV1RequestOpcode.createParametricCreator) {
                $0.newId(4)
            }
            for (opcode, arguments) in requests {
                b.request(object: 4, opcode: opcode) { message in
                    for argument in arguments { message.uint(argument) }
                }
            }
            #expect(client.send(b))
            client.pump()
            let received = protocolError(client.drainEvents())
            #expect(received?.object == 4, "\(name)")
            #expect(received?.code == error.rawValue, "\(name)")
            client.destroy()
        }
    }

    @Test func maximumICCProfile() throws {
        let size = 32 << 20
        var usage = rusage()
        _ = unsafe getrusage(Int32(RUSAGE_SELF.rawValue), &usage)
        let before = usage.ru_maxrss
        let header = Self.displayProfile()
        var profile = [UInt8](repeating: 0, count: size)
        profile.replaceSubrange(header.indices, with: header)
        profile[0] = UInt8(size >> 24)
        profile[1] = 0
        profile[2] = 0
        profile[3] = 0
        let prepared = try #require(SurfaceColorSpace.icc(profile).preparedForRendering())
        #expect(prepared == SurfaceColorSpace.icc(header).preparedForRendering())
        _ = unsafe getrusage(Int32(RUSAGE_SELF.rawValue), &usage)
        print("ICC bytes=\(size) peakKiB=\(before)/\(usage.ru_maxrss)")
    }

    @Test func preparingAnICCProfileDropsTheSourceBytes() throws {
        let source = SurfaceColorSpace.icc(Self.displayProfile())
        let prepared = try #require(source.preparedForRendering())
        guard case .calibrated(.curve(let curve), let matrix) = prepared else {
            Issue.record("expected a compact RGB transform")
            return
        }
        #expect(matrix.count == 9)
        #expect(abs(curve.g - 2.2) < 0.001)
        #expect(prepared.isConvertible)
        #expect(prepared.preparedForRendering() == prepared)
        #expect(
            !SurfaceColorSpace.calibrated(transfer: .curve(curve), toXYZ: []).isConvertible)
    }

    @Test func iccCreatorsValidateTheirFile() throws {
        let runtime = try runtime()
        let profile = Self.displayProfile()
        enum Outcome {
            case ready, failed(WpImageDescriptionV1Cause), error(
                WpImageDescriptionCreatorIccV1Error)
        }
        let cases: [(String, [UInt8], UInt32, UInt32, Outcome)] = [
            ("a display profile", profile, 0, UInt32(profile.count), .ready),
            ("a profile after a prefix", [0, 0, 0, 0] + profile, 4, UInt32(profile.count), .ready),
            (
                "an input profile", Self.displayProfile(deviceClass: "scnr"), 0,
                UInt32(profile.count), .failed(.unsupported)
            ),
            ("not a profile", [UInt8](repeating: 7, count: 256), 0, 256, .failed(.unsupported)),
            ("zero length", profile, 0, 0, .error(.badSize)),
            ("past the file", profile, 16, UInt32(profile.count), .error(.outOfFile)),
        ]
        for (name, bytes, offset, length, outcome) in cases {
            let client = try #require(WaylandTestClient(display: runtime.router.display))
            var b = WireBuilder()
            try bind(&b, "wp_color_manager_v1", 3, client.globals())
            b.request(object: 3, opcode: WpColorManagerV1RequestOpcode.createIccCreator) {
                $0.newId(4)
            }
            b.request(object: 4, opcode: WpImageDescriptionCreatorIccV1RequestOpcode.setIccFile) {
                $0.uint(offset)
                $0.uint(length)
            }
            b.request(object: 4, opcode: WpImageDescriptionCreatorIccV1RequestOpcode.create) {
                $0.newId(5)
            }
            try client.send(b, fds: memfd(bytes))
            client.pump()
            let events = client.drainEvents()
            switch outcome {
            case .ready:
                #expect(protocolError(events) == nil, "\(name)")
                #expect(readyIdentity(events, 5) != nil, "\(name)")
            case .failed(let cause):
                #expect(protocolError(events) == nil, "\(name)")
                #expect(failureCause(events, 5) == cause.rawValue, "\(name)")
            case .error(let error):
                #expect(protocolError(events)?.object == 4, "\(name)")
                #expect(protocolError(events)?.code == error.rawValue, "\(name)")
            }
            client.destroy()
        }
    }

    @Test func predefinedDescriptionsAllowNoInformation() throws {
        let runtime = try runtime()
        let client = try #require(WaylandTestClient(display: runtime.router.display))
        var b = WireBuilder()
        try bind(&b, "wp_color_manager_v1", 3, client.globals())
        b.request(object: 3, opcode: WpColorManagerV1RequestOpcode.createWindowsScrgb) {
            $0.newId(4)
        }
        b.request(object: 4, opcode: WpImageDescriptionV1RequestOpcode.getInformation) {
            $0.newId(5)
        }
        #expect(client.send(b))
        client.pump()
        let events = client.drainEvents()
        #expect(readyIdentity(events, 4) != nil)
        #expect(protocolError(events)?.object == 4)
        #expect(protocolError(events)?.code == WpImageDescriptionV1Error.noInformation.rawValue)
    }

    // MARK: - Outputs

    private static func displayP3Gamma22() -> OutputColorState {
        OutputColorState(
            source: .edid, primaries: .displayP3, transfer: .gamma(2.2),
            luminance: OutputLuminance(minimum: 0.2, referenceWhite: 120, maximum: 300))
    }

    @Test func anOutputDescribesWhatItShowsAndAnnouncesChanges() throws {
        let runtime = try runtime()
        var state = testOutput(id: 41, pixelWidth: 1920, pixelHeight: 1080, name: "DP-1")
        state.color = Self.displayP3Gamma22()
        runtime.applyOutput(state)

        let client = try #require(WaylandTestClient(display: runtime.router.display))
        let globals = client.globals()
        let (output, manager, colorOutput, description, info) =
            (UInt32(3), UInt32(4), UInt32(5), UInt32(6), UInt32(7))
        var b = WireBuilder()
        try bind(&b, "wl_output", output, globals)
        try bind(&b, "wp_color_manager_v1", manager, globals)
        b.request(object: manager, opcode: WpColorManagerV1RequestOpcode.getOutput) {
            $0.newId(colorOutput)
            $0.object(output)
        }
        b.request(
            object: colorOutput, opcode: WpColorManagementOutputV1RequestOpcode.getImageDescription
        ) {
            $0.newId(description)
        }
        b.request(object: description, opcode: WpImageDescriptionV1RequestOpcode.getInformation) {
            $0.newId(info)
        }
        #expect(client.send(b))
        client.pump()
        let events = client.drainEvents()
        #expect(protocolError(events) == nil)
        #expect(readyIdentity(events, description) != nil)

        let infoEvents = events.filter { $0.objectId == info }
        func event(_ opcode: WpImageDescriptionInfoV1EventOpcode) -> WireMessage? {
            infoEvents.first { $0.opcode == opcode.rawValue }
        }
        let primaries = try #require(event(.primaries))
        #expect(primaries.i32(0) == 680_000)  // red x
        #expect(primaries.i32(24) == 312_700)  // white x
        #expect(event(.primariesNamed)?.u32(0) == WpColorManagerV1Primaries.displayP3.rawValue)
        #expect(event(.tfPower)?.u32(0) == 22_000)
        let luminances = try #require(event(.luminances))
        #expect(luminances.u32(0) == 2_000)  // 0.2 cd/m², times ten thousand
        // An SDR output's maximum is its reference white: the final pass
        // shows the working space's one at it.
        #expect(luminances.u32(4) == 120)
        #expect(luminances.u32(8) == 120)
        #expect(infoEvents.last?.opcode == WpImageDescriptionInfoV1EventOpcode.done.rawValue)

        // A color change announces itself before the output's done.
        state.color = .sRGBDefault
        runtime.applyOutput(state)
        runtime.router.flushClients()
        let changed = client.drainEvents()
        let announced = try #require(
            changed.firstIndex {
                $0.objectId == colorOutput
                    && $0.opcode
                        == WpColorManagementOutputV1EventOpcode.imageDescriptionChanged.rawValue
            })
        let done = try #require(
            changed.firstIndex {
                $0.objectId == output && $0.opcode == WlOutputEventOpcode.done.rawValue
            })
        #expect(announced < done)

        // An unchanged color announces nothing.
        state.logicalX = 100
        runtime.applyOutput(state)
        runtime.router.flushClients()
        #expect(
            !client.drainEvents().contains {
                $0.objectId == colorOutput
                    && $0.opcode
                        == WpColorManagementOutputV1EventOpcode.imageDescriptionChanged.rawValue
            })
    }

    @Test func aSurfacePrefersItsOutputsDescriptionAndFollowsItsChanges() throws {
        let runtime = try runtime()
        var state = testOutput(id: 42, pixelWidth: 1920, pixelHeight: 1080, name: "DP-2")
        state.color = Self.displayP3Gamma22()
        runtime.applyOutput(state)

        let client = try #require(WaylandTestClient(display: runtime.router.display))
        let globals = client.globals()
        let (output, compositor, manager, surface, feedback, colorOutput) =
            (UInt32(3), UInt32(4), UInt32(5), UInt32(6), UInt32(7), UInt32(8))
        var b = WireBuilder()
        try bind(&b, "wl_output", output, globals)
        try bind(&b, "wl_compositor", compositor, globals)
        try bind(&b, "wp_color_manager_v1", manager, globals)
        b.request(object: compositor, opcode: WlCompositorRequestOpcode.createSurface) {
            $0.newId(surface)
        }
        b.request(object: manager, opcode: WpColorManagerV1RequestOpcode.getSurfaceFeedback) {
            $0.newId(feedback)
            $0.object(surface)
        }
        b.request(object: manager, opcode: WpColorManagerV1RequestOpcode.getOutput) {
            $0.newId(colorOutput)
            $0.object(output)
        }
        b.request(
            object: colorOutput, opcode: WpColorManagementOutputV1RequestOpcode.getImageDescription
        ) {
            $0.newId(9)
        }
        b.request(
            object: feedback, opcode: WpColorManagementSurfaceFeedbackV1RequestOpcode.getPreferred
        ) {
            $0.newId(10)
        }
        #expect(client.send(b))
        client.pump()
        let events = client.drainEvents()
        let outputIdentity = try #require(readyIdentity(events, 9))
        #expect(readyIdentity(events, 10) == outputIdentity)

        let server = try #require(
            runtime.compositor.liveSurfaceIDs.lazy.compactMap { runtime.compositor.surface(id: $0) }
                .first { $0.protocolResource?.objectID == surface })
        server.updateEnteredOutputs([42])
        runtime.router.flushClients()
        // Entering the output it already preferred changes nothing.
        #expect(
            WireMessage.first(
                client.drainEvents(), object: feedback,
                event: WpColorManagementSurfaceFeedbackV1EventOpcode.preferredChanged2) == nil)

        state.color = .sRGBDefault
        runtime.applyOutput(state)
        runtime.router.flushClients()
        let changed = try #require(
            WireMessage.first(
                client.drainEvents(), object: feedback,
                event: WpColorManagementSurfaceFeedbackV1EventOpcode.preferredChanged2))
        let identity = UInt64(changed.u32(0)) << 32 | UInt64(changed.u32(4))
        #expect(identity != outputIdentity)

        var again = WireBuilder()
        again.request(
            object: feedback,
            opcode: WpColorManagementSurfaceFeedbackV1RequestOpcode.getPreferredParametric
        ) {
            $0.newId(11)
        }
        #expect(client.send(again))
        client.pump()
        #expect(readyIdentity(client.drainEvents(), 11) == identity)
    }

    // MARK: - Color representation

    @Test func colorRepresentationAdvertisesWhatTheRendererImports() throws {
        let runtime = try runtime()
        let client = try #require(WaylandTestClient(display: runtime.router.display))
        var b = WireBuilder()
        try bind(&b, "wp_color_representation_manager_v1", 3, client.globals())
        #expect(client.send(b))
        client.pump()
        let events = client.drainEvents().filter { $0.objectId == 3 }
        let alphaModes = events.filter {
            $0.opcode == WpColorRepresentationManagerV1EventOpcode.supportedAlphaMode.rawValue
        }
        #expect(
            alphaModes.map { $0.u32(0) }
                == [
                    WpColorRepresentationSurfaceV1AlphaMode.premultipliedElectrical,
                    .premultipliedOptical, .straight,
                ].map(\.rawValue))
        let combinations = events.filter {
            $0.opcode
                == WpColorRepresentationManagerV1EventOpcode.supportedCoefficientsAndRanges.rawValue
        }
        typealias Coefficients = WpColorRepresentationSurfaceV1Coefficients
        typealias Range = WpColorRepresentationSurfaceV1Range
        let expected: [(Coefficients, Range)] = [
            (.identity, .full), (.bt601, .full), (.bt601, .limited), (.bt709, .full),
            (.bt709, .limited), (.bt2020, .full), (.bt2020, .limited),
        ]
        #expect(
            combinations.map { [$0.u32(0), $0.u32(4)] }
                == expected.map { [$0.0.rawValue, $0.1.rawValue] })
        #expect(events.last?.opcode == WpColorRepresentationManagerV1EventOpcode.done.rawValue)
    }

    /// Each misuse of a surface's color representation disconnects the
    /// client with the error the protocol names for it.
    @Test func colorRepresentationRefusesMisuse() throws {
        let runtime = try runtime()
        typealias Opcode = WpColorRepresentationSurfaceV1RequestOpcode
        typealias SurfaceError = WpColorRepresentationSurfaceV1Error
        let (compositor, manager, shm, surface, representation, pool, buffer) =
            (UInt32(3), UInt32(4), UInt32(5), UInt32(6), UInt32(7), UInt32(8), UInt32(9))
        enum Then { case nothing, secondObject, commitWithBuffer }
        let cases: [(String, Opcode?, [UInt32], Then, (object: UInt32, code: UInt32)?)] = [
            (
                "a second object", nil, [], .secondObject,
                (manager, WpColorRepresentationManagerV1Error.surfaceExists.rawValue)
            ),
            (
                "an unknown alpha mode", .setAlphaMode,
                [WpColorRepresentationSurfaceV1AlphaMode.straight.rawValue + 1], .nothing,
                (representation, SurfaceError.alphaMode.rawValue)
            ),
            (
                "limited-range identity", .setCoefficientsAndRange,
                [
                    WpColorRepresentationSurfaceV1Coefficients.identity.rawValue,
                    WpColorRepresentationSurfaceV1Range.limited.rawValue,
                ], .nothing,
                (representation, SurfaceError.coefficients.rawValue)
            ),
            (
                "ICtCp", .setCoefficientsAndRange,
                [
                    WpColorRepresentationSurfaceV1Coefficients.ictcp.rawValue,
                    WpColorRepresentationSurfaceV1Range.limited.rawValue,
                ], .nothing,
                (representation, SurfaceError.coefficients.rawValue)
            ),
            (
                "BT.709 on an RGB buffer", .setCoefficientsAndRange,
                [
                    WpColorRepresentationSurfaceV1Coefficients.bt709.rawValue,
                    WpColorRepresentationSurfaceV1Range.limited.rawValue,
                ], .commitWithBuffer,
                (representation, SurfaceError.pixelFormat.rawValue)
            ),
            (
                "chroma location zero", .setChromaLocation, [0], .nothing,
                (representation, SurfaceError.chromaLocation.rawValue)
            ),
            (
                "a chroma location on an RGB buffer", .setChromaLocation,
                [WpColorRepresentationSurfaceV1ChromaLocation.type0.rawValue], .commitWithBuffer,
                (representation, SurfaceError.pixelFormat.rawValue)
            ),
            (
                "identity at full range on an RGB buffer", .setCoefficientsAndRange,
                [
                    WpColorRepresentationSurfaceV1Coefficients.identity.rawValue,
                    WpColorRepresentationSurfaceV1Range.full.rawValue,
                ], .commitWithBuffer, nil
            ),
        ]
        for (name, opcode, arguments, then, expected) in cases {
            let client = try #require(WaylandTestClient(display: runtime.router.display))
            let globals = client.globals()
            var b = WireBuilder()
            try bind(&b, "wl_compositor", compositor, globals)
            try bind(&b, "wp_color_representation_manager_v1", manager, globals)
            try bind(&b, "wl_shm", shm, globals)
            b.request(object: compositor, opcode: WlCompositorRequestOpcode.createSurface) {
                $0.newId(surface)
            }
            b.request(
                object: manager, opcode: WpColorRepresentationManagerV1RequestOpcode.getSurface
            ) {
                $0.newId(representation)
                $0.object(surface)
            }
            if let opcode {
                b.request(object: representation, opcode: opcode) { message in
                    for argument in arguments { message.uint(argument) }
                }
            }
            switch then {
            case .nothing:
                #expect(client.send(b))
            case .secondObject:
                b.request(
                    object: manager, opcode: WpColorRepresentationManagerV1RequestOpcode.getSurface
                ) {
                    $0.newId(pool)
                    $0.object(surface)
                }
                #expect(client.send(b))
            case .commitWithBuffer:
                let (width, height): (UInt32, UInt32) = (4, 4)
                b.request(object: shm, opcode: WlShmRequestOpcode.createPool) {
                    $0.newId(pool)
                    $0.int(Int32(width * height * 4))
                }
                b.request(object: pool, opcode: WlShmPoolRequestOpcode.createBuffer) {
                    $0.newId(buffer)
                    $0.int(0)
                    $0.int(Int32(width))
                    $0.int(Int32(height))
                    $0.int(Int32(width * 4))
                    $0.uint(1)  // XRGB8888
                }
                b.request(object: surface, opcode: WlSurfaceRequestOpcode.attach) {
                    $0.object(buffer)
                    $0.int(0)
                    $0.int(0)
                }
                b.request(object: surface, opcode: WlSurfaceRequestOpcode.commit) { _ in }
                try client.send(
                    b, fds: memfd([UInt8](repeating: 0, count: Int(width * height * 4))))
            }
            client.pump()
            let error = protocolError(client.drainEvents())
            #expect(error?.object == expected?.object, "\(name)")
            #expect(error?.code == expected?.code, "\(name)")
            client.destroy()
        }
    }
}
