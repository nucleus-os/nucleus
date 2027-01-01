internal import DmaBufLayout
import Drm
import Glibc
import CompositorDrmC
import BitmeadowGraphics
import RenderModel
import Testing

@testable import CompositorRendererLinux
@testable import Renderer

// commit assembly (property set, flags, VRR latch, lifecycle drain) is checked
// against synthetic props — hardware-independent. The fixture's best-effort real
// discover + KMS test-only commit (which asserted nothing) is dropped.
@Suite struct DrmOutputTests {
    private final class Frame {}

    @Test func aJointBandwidthFailureTriesCompatibleLayouts() {
        typealias Layout = DeviceLayoutSearch.Layout
        let expected: [[UInt64: Layout]] = [
            [1: .composed, 2: .composed],
            [1: .explicit(7), 2: .composed],
            [1: .explicit(7), 2: .explicit(9)],
            [1: .explicit(8), 2: .composed],
            [1: .explicit(8), 2: .explicit(9)],
            [1: .composed, 2: .explicit(9)],
        ]
        var search = DeviceLayoutSearch(modifiers: [1: [7, 8], 2: [9]])
        #expect(Array(search) == expected)
        while search.next() != nil {}
        #expect(search.next() == nil, "an exhausted search started over")
        // An output with one layout stays composed beside the others.
        #expect(
            Array(DeviceLayoutSearch(modifiers: [1: [], 2: [9]]))
                == [[1: .composed, 2: .composed], [1: .composed, 2: .explicit(9)]])
    }

    @Test func aSuccessfulProbeReservesNothingAndTheRealRequestCanFail() {
        let output = Self.makeOutput()
        var old: Frame? = Frame()
        weak let front = old
        output.noteScanoutCommitAccepted(cookie: 1, retaining: old!)
        output.notePageFlipComplete(cookie: 1, crtc: 0)
        old = nil
        let proposed = DrmOutput.Proposal(
            state: .init(
                framebufferID: 3, inFenceFD: 8, vrrEnabled: false,
                cursor: .init(fbId: 55, placement: nil),
                writeback: .init(framebufferID: 7, outFencePointer: 42)), modeset: false,
            requiresTest: true)
        var calls = 0
        let result = output.submit(
            proposed, retaining: Frame(), cursor: Frame()
        ) {
            state, flags, cookie in
            let testing = cookie == nil
            calls += 1
            var expected = proposed.state
            if testing { expected.writeback?.outFencePointer = 0 }
            #expect(state == expected)
            #expect(flags & drmModeAtomicAllowModeset == 0)
            #expect((flags & drmModeAtomicNonblock == 0) == testing)
            return testing ? 0 : -EINVAL
        }
        #expect(result == -EINVAL)
        #expect(calls == 2)
        #expect(output.lastAttempt == "commit")
        let failedTest = output.submit(
            proposed, retaining: Frame(), cursor: nil
        ) {
            _, _, cookie in
            #expect(cookie == nil)
            return -EINVAL
        }
        #expect(failedTest == -EINVAL)
        #expect(output.lastAttempt == "test")
        #expect(front != nil)
        #expect(!output.notePageFlipComplete(cookie: 1, crtc: 0))
        #expect(!output.pageFlipPending)
    }

    @Test func boundedFixedRetryPreservesTheFrameAndStopsProbing() {
        let output = Self.makeOutput(vrrCapable: true)
        var counts: [Int] = []
        for _ in 0..<3 {
            let proposed = DrmOutput.Proposal(
                state: .init(
                    framebufferID: 54, inFenceFD: 12,
                    vrrEnabled: output.requestedVrr(clientFillsOutput: true),
                    cursor: .init(fbId: 77, placement: nil)), modeset: !output.active,
                requiresTest: false)
            var calls = 0
            let result = output.submit(
                proposed, retaining: Frame(), cursor: Frame()
            ) {
                state, flags, cookie in
                calls += 1
                var expected = proposed.state
                expected.vrrEnabled = state.vrrEnabled
                #expect(state == expected)
                if state.vrrEnabled {
                    #expect(cookie == nil)
                    #expect(flags & drmModeAtomicAllowModeset != 0)
                    return -ENOSPC
                }
                return 0
            }
            counts.append(calls)
            #expect(result == 0)
            #expect(output.notePageFlipComplete(cookie: output.pendingCookie ?? 0, crtc: 0))
            #expect(!output.vrr.enabled)
        }
        #expect(counts == [3, 3, 1])
        #expect(!output.requestedVrr(clientFillsOutput: true))
    }

    /// Synthetic props with every required id present (distinct non-zero ids).
    static func syntheticProps() -> AtomicProps {
        AtomicProps(
            connCrtcId: 1, connBroadcastRgb: 2,
            crtcActive: 10, crtcModeId: 11, crtcVrrEnabled: 12, crtcOutFencePtr: 13,
            crtcGammaLut: 14, crtcDegammaLut: 15, crtcCtm: 16,
            planeFbId: 20, planeCrtcId: 21, planeSrcX: 22, planeSrcY: 23, planeSrcW: 24,
            planeSrcH: 25,
            planeCrtcX: 26, planeCrtcY: 27, planeCrtcW: 28, planeCrtcH: 29,
            planeInFenceFd: 30, planeColorRange: 31)
    }

    static func makeOutput(
        vrrCapable: Bool = false, ids: DrmCommitIDs = DrmCommitIDs()
    ) -> DrmOutput {
        DrmOutput(
            device: DrmDeviceLifetime(adopting: -1) { _ in },
            connectorId: 100, crtcId: 200, planeId: 300,
            modeBlobId: 0xabc, width: 1920, height: 1080, props: syntheticProps(),
            vrrCapable: vrrCapable, commitIDs: ids)
    }

    @Test func aTimedFlipOnlyReplacesAnEquivalentComposedPrimary() {
        let output = Self.makeOutput()
        var frame = DrmOutput.Proposal(
            state: .init(framebufferID: 1, inFenceFD: 4, vrrEnabled: false, cursor: nil),
            modeset: false, requiresTest: false, composed: true)
        func properties(_ frame: DrmOutput.Proposal) -> [UInt32: UInt64]? {
            guard var builder = AtomicRequestBuilder(),
                output.addTimedPrimary(frame, into: &builder)
            else { return nil }
            return Dictionary(
                uniqueKeysWithValues: builder.entries.map { ($0.propertyId, $0.value) })
        }
        func accept(_ proposal: DrmOutput.Proposal) {
            let result = output.submit(proposal, retaining: Frame(), cursor: nil) { _, _, _ in 0 }
            #expect(result == 0)
            #expect(output.notePageFlipComplete(cookie: output.pendingCookie ?? 0, crtc: 0))
        }
        output.noteBlockingModeset(retaining: Frame())
        #expect(properties(frame) == nil)
        accept(frame)
        frame.state.framebufferID = 2
        frame.state.inFenceFD = 9
        #expect(properties(frame) == [20: 2, 30: 9])
        var changes = [DrmOutput.Proposal](repeating: frame, count: 6)
        changes[0].composed = false
        changes[1].state.vrrEnabled = true
        changes[2].state.planeColor = .init(pipeline: nil, settings: [])
        changes[3].state.writeback = .init(framebufferID: 3, outFencePointer: 0)
        changes[4].state.overlay = .init(
            framebufferID: 9, area: RegionRect(x: 0, y: 0, width: 12, height: 12), planeColor: nil)
        changes[5].state.inFenceFD = -1
        for change in changes { #expect(properties(change) == nil) }
        let refusal = output.submit(changes[0], retaining: Frame(), cursor: nil) { _, _, _ in
            -EINVAL
        }
        #expect(refusal == -EINVAL)
        #expect(properties(frame) != nil)
        accept(changes[0])
        #expect(properties(frame) == nil)
        accept(frame)
        output.forgetComposition()
        #expect(properties(frame) == nil)
    }

    @Test func scanoutCommitAssembly() {
        let output = Self.makeOutput()

        // Assemble a scanout commit into a builder and inspect the recorded set.
        guard var builder = AtomicRequestBuilder() else {
            Issue.record("builder-alloc")
            return
        }
        let assembled = output.addAtomicState(
            .active(
                DrmAtomicOutputState.Active(
                    framebufferID: 0xfb,
                    inFenceFD: 42,
                    vrrEnabled: false,
                    cursor: nil)),
            into: &builder)
        #expect(assembled, "assemble-ok")

        func value(_ label: String) -> UInt64? {
            builder.entries.first { $0.label == label }?.value
        }
        // Connector routing + CRTC active/mode.
        #expect(value("connector.CRTC_ID") == 200, "assemble-connector-crtc")
        #expect(value("crtc.ACTIVE") == 1, "assemble-active")
        #expect(value("crtc.MODE_ID") == 0xabc, "assemble-mode")
        // Primary plane: fb id, 16.16 source size, full-output CRTC rect.
        #expect(value("plane.FB_ID") == 0xfb, "assemble-fb")
        #expect(
            value("plane.SRC_W") == UInt64(1920) << 16
                && value("plane.SRC_H") == UInt64(1080) << 16,
            "assemble-src-fixed-point")
        #expect(
            value("plane.CRTC_W") == 1920 && value("plane.CRTC_H") == 1080, "assemble-crtc-rect")
        #expect(value("plane.IN_FENCE_FD") == 42, "assemble-in-fence")
        #expect(output.supportsInFence, "reports-in-fence-support")
        // Gamma/color pipeline present; COLOR_RANGE added once (by plane state).
        #expect(
            value("connector.Broadcast RGB") == 1 && value("crtc.GAMMA_LUT") != nil,
            "assemble-color-pipeline")
        let colorRangeCount = builder.entries.filter { $0.label == "plane.COLOR_RANGE" }.count
        #expect(colorRangeCount == 1, "assemble-color-range-once")
        // VRR_ENABLED is added (value 0) whenever the prop exists: the
        // requested state is written regardless of capability.
        #expect(value("crtc.VRR_ENABLED") == 0, "assemble-vrr-disabled-value")
    }

    /// Each frame sets the range its plane reads by exactly once, so what one
    /// video declared never decodes the next picture.
    @Test func eachFrameSaysHowItsPlaneDecodes() throws {
        let properties = try #require(
            DrmDecodingProperties(plane: [
                DrmPropertyEntry(
                    id: 32, value: 0, name: "COLOR_ENCODING",
                    enums: [DrmEnumValue(name: "ITU-R BT.2020 YCbCr", value: 2)]),
                DrmPropertyEntry(
                    id: 31, value: 0, name: "COLOR_RANGE",
                    enums: [
                        DrmEnumValue(name: "YCbCr limited range", value: 0),
                        DrmEnumValue(name: "YCbCr full range", value: 1),
                    ]),
            ]))
        var limited = YCbCrEncoding.undeclared
        limited.matrix = .bt2020
        let video = try #require(DrmVideo(format: DrmFourcc.p010, encoding: limited))
        let solution = try #require(
            DrmPlaneColorSolution.decoding(video, by: .properties(properties), then: nil, on: nil))
        let output = Self.makeOutput()
        for (planeColor, encodings, range) in [
            (solution, [2], 0), (nil, [], 1),
        ] as [(DrmPlaneColorSolution?, [UInt64], UInt64)] {
            guard var builder = AtomicRequestBuilder() else {
                Issue.record("builder-alloc")
                return
            }
            #expect(
                output.addAtomicState(
                    .active(
                        DrmAtomicOutputState.Active(
                            framebufferID: 1, vrrEnabled: false, cursor: nil,
                            planeColor: planeColor)),
                    into: &builder))
            func values(_ label: String) -> [UInt64] {
                builder.entries.filter { $0.label == label }.map(\.value)
            }
            #expect(values("plane.COLOR_ENCODING") == encodings)
            #expect(values("plane.COLOR_RANGE") == [range])
        }
    }

    /// A CRTC keeps the output curve an earlier commit or program left, so a
    /// frame without one and a disabled output both clear it.
    @Test func commitsWithoutAnOutputCurveClearIt() {
        var props = Self.syntheticProps()
        props.crtcOutputCurve = NvidiaOutputCurveProperties(
            transferFunction: 40, table: 41, divisor: 42, defaultFunction: 0,
            perceptualQuantizer: 2)
        let output = DrmOutput(
            device: DrmDeviceLifetime(adopting: -1) { _ in },
            connectorId: 100, crtcId: 200, planeId: 300,
            modeBlobId: 1, width: 640, height: 480, props: props)
        let frame = DrmAtomicOutputState.Active(
            framebufferID: 1, inFenceFD: -1, vrrEnabled: false, cursor: nil)
        for state in [DrmAtomicOutputState.active(frame), .disabled] {
            guard var builder = AtomicRequestBuilder() else {
                Issue.record("builder-alloc")
                return
            }
            #expect(output.addAtomicState(state, into: &builder))
            func value(_ label: String) -> UInt64? {
                builder.entries.first { $0.label == label }?.value
            }
            #expect(value("crtc.NV_CRTC_REGAMMA_TF") == 0)
            #expect(value("crtc.NV_CRTC_REGAMMA_LUT") == 0)
            #expect(value("crtc.NV_CRTC_REGAMMA_DIVISOR") == UInt64(1) << 32)
        }
    }

    private static let planeNames = [
        "FB_ID", "CRTC_ID", "SRC_X", "SRC_Y", "SRC_W", "SRC_H", "CRTC_X", "CRTC_Y", "CRTC_W",
        "CRTC_H", "IN_FENCE_FD",
    ]

    /// An overlay plane's properties, at `zpos` where the driver says.
    private static func overlayEntries(zpos: UInt64? = nil) -> [DrmPropertyEntry] {
        var entries = planeNames.enumerated().map {
            DrmPropertyEntry(id: 50 + UInt32($0.offset), value: 0, name: $0.element)
        }
        entries.append(
            DrmPropertyEntry(
                id: 70, value: 0, name: "pixel blend mode",
                enums: [
                    DrmEnumValue(name: "Pre-multiplied", value: 0),
                    DrmEnumValue(name: "None", value: 2),
                ]))
        if let zpos { entries.append(DrmPropertyEntry(id: 71, value: zpos, name: "zpos")) }
        return entries
    }

    /// The overlay shows its own part of its buffer, opaque and unscaled. A
    /// frame without one and a disabled output both turn it off.
    @Test func everyCommitSaysWhatTheOverlayShows() throws {
        let overlay = try #require(
            DrmOverlayPlane.make(
                planeId: 400, plane: Self.overlayEntries(), primary: [], cursor: [],
                colorPipelines: nil))
        let output = DrmOutput(
            device: DrmDeviceLifetime(adopting: -1) { _ in },
            connectorId: 100, crtcId: 200, planeId: 300,
            modeBlobId: 1, width: 640, height: 480, props: Self.syntheticProps(),
            overlayPlane: overlay)
        func values(_ state: DrmAtomicOutputState) -> [String: UInt64] {
            guard var builder = AtomicRequestBuilder() else {
                Issue.record("builder-alloc")
                return [:]
            }
            #expect(output.addAtomicState(state, into: &builder))
            let entries = builder.entries.filter { $0.label.hasPrefix("overlay.") }
            return Dictionary(uniqueKeysWithValues: entries.map { ($0.label, $0.value) })
        }
        var frame = DrmAtomicOutputState.Active(
            framebufferID: 1, inFenceFD: -1, vrrEnabled: false, cursor: nil)
        let off: [String: UInt64] = ["overlay.FB_ID": 0, "overlay.CRTC_ID": 0]
        #expect(values(.active(frame)) == off)
        #expect(values(.disabled) == off)

        frame.overlay = .init(
            framebufferID: 9, inFenceFD: 5,
            area: RegionRect(x: 11, y: 22, width: 33, height: 44), planeColor: nil)
        #expect(
            values(.active(frame)) == [
                "overlay.FB_ID": 9, "overlay.CRTC_ID": 200, "overlay.IN_FENCE_FD": 5,
                "overlay.SRC_X": 11 << 16, "overlay.SRC_Y": 22 << 16,
                "overlay.SRC_W": 33 << 16, "overlay.SRC_H": 44 << 16,
                "overlay.CRTC_X": 11, "overlay.CRTC_Y": 22, "overlay.CRTC_W": 33,
                "overlay.CRTC_H": 44, "overlay.pixel blend mode": 2,
            ])
    }

    @Test func anOverlayLiesBetweenTheFrameAndTheCursor() {
        func isUsable(_ own: UInt64?, above primary: UInt64, below cursor: UInt64) -> Bool {
            DrmOverlayPlane.make(
                planeId: 400, plane: Self.overlayEntries(zpos: own),
                primary: [DrmPropertyEntry(id: 1, value: primary, name: "zpos")],
                cursor: [DrmPropertyEntry(id: 1, value: cursor, name: "zpos")],
                colorPipelines: nil) != nil
        }
        #expect(isUsable(1, above: 0, below: 2))
        #expect(isUsable(nil, above: 0, below: 2))
        #expect(!isUsable(0, above: 1, below: 2))
        #expect(!isUsable(3, above: 0, below: 2))
        // One that cannot wait for the GPU would show an undrawn frame.
        #expect(
            DrmOverlayPlane.make(
                planeId: 400, plane: Self.overlayEntries().filter { $0.name != "IN_FENCE_FD" },
                primary: [], cursor: [], colorPipelines: nil) == nil)
    }

    /// Clearing what a dead compositor left touches only what holds a color
    /// program.
    @Test func clearingColorTouchesOnlyProgramsThatAreSet() {
        let crtc = [
            DrmPropertyEntry(id: 1, value: 1, name: "ACTIVE"),
            DrmPropertyEntry(id: 2, value: 2, name: "NV_CRTC_REGAMMA_TF"),
            DrmPropertyEntry(id: 3, value: 77, name: "NV_CRTC_REGAMMA_LUT"),
            DrmPropertyEntry(id: 4, value: UInt64(2) << 32, name: "NV_CRTC_REGAMMA_DIVISOR"),
        ]
        let changes = DrmColorReset.changes(9, crtc)
        #expect(changes.map(\.propertyId) == [2, 3, 4])
        #expect(changes.map(\.value) == [0, 0, UInt64(1) << 32])
        #expect(changes.allSatisfy { $0.objectId == 9 })
        let cleared = zip(crtc.dropFirst(), changes).map {
            DrmPropertyEntry(id: $0.id, value: $1.value, name: $0.name)
        }
        #expect(DrmColorReset.changes(9, cleared).isEmpty)

        let plane = [
            DrmPropertyEntry(id: 5, value: 0, name: "COLOR_PIPELINE"),
            DrmPropertyEntry(id: 6, value: 920, name: "NV_PLANE_DEGAMMA_LUT"),
            DrmPropertyEntry(id: 7, value: UInt64(1) << 32, name: "NV_PLANE_DEGAMMA_MULTIPLIER"),
            DrmPropertyEntry(id: 8, value: 921, name: "NV_PLANE_BLEND_CTM"),
        ]
        #expect(DrmColorReset.changes(4, plane).isEmpty)
        let remains = DrmColorReset.remains(4, plane)
        #expect(remains.map(\.propertyId) == [6, 8])
        #expect(remains.allSatisfy { $0.objectId == 4 && $0.value == 0 })
    }

    @Test func scanoutCommitOmitsUnavailableFence() {
        var props = Self.syntheticProps()
        props.planeInFenceFd = 0
        let output = DrmOutput(
            device: DrmDeviceLifetime(adopting: -1) { _ in },
            connectorId: 100, crtcId: 200, planeId: 300,
            modeBlobId: 1, width: 640, height: 480, props: props)
        var builder = AtomicRequestBuilder()!
        #expect(
            output.addAtomicState(
                .active(
                    DrmAtomicOutputState.Active(
                        framebufferID: 1,
                        inFenceFD: 42,
                        vrrEnabled: false,
                        cursor: nil)),
                into: &builder))
        #expect(!output.supportsInFence)
        #expect(!builder.entries.contains { $0.label == "plane.IN_FENCE_FD" })
    }

    @Test func vrrCommit() {
        // VRR-capable output adds VRR_ENABLED and the toggle forces a modeset.
        let vrrOut = Self.makeOutput(vrrCapable: true)
        var vb = AtomicRequestBuilder()!
        vrrOut.addAtomicState(
            .active(
                DrmAtomicOutputState.Active(
                    framebufferID: 1,
                    vrrEnabled: true,
                    cursor: nil)),
            into: &vb)
        #expect(
            vb.entries.contains { $0.label == "crtc.VRR_ENABLED" && $0.value == 1 },
            "assemble-vrr-enabled")
        #expect(vrrOut.requestedVrr(clientFillsOutput: true), "vrr-requested-when-eligible")
        #expect(!vrrOut.requestedVrr(clientFillsOutput: false), "vrr-not-requested-otherwise")
        let flags = vrrOut.commitFlags(requestedVrr: true, pageFlipEvent: true, modeset: false)
        #expect(flags & drmModeAtomicAllowModeset != 0, "flags-vrr-toggle-modeset")
        #expect(flags & UInt32(DRM_MODE_PAGE_FLIP_EVENT) != 0, "flags-page-flip-event")
        #expect(flags & drmModeAtomicNonblock != 0, "live page flips must not block until vblank")
        let teardownStyle = vrrOut.commitFlags(
            requestedVrr: false, pageFlipEvent: false, modeset: true)
        #expect(teardownStyle & drmModeAtomicNonblock == 0, "eventless modesets remain blocking")
    }

    @Test func hasRequiredGating() {
        // hasRequired gating: drop a required plane prop → assembly refuses.
        var incomplete = Self.syntheticProps()
        incomplete.planeFbId = 0
        let badOutput = DrmOutput(
            device: DrmDeviceLifetime(adopting: -1) { _ in },
            connectorId: 1, crtcId: 2, planeId: 3, modeBlobId: 0,
            width: 100, height: 100, props: incomplete)
        var bb = AtomicRequestBuilder()!
        #expect(
            !badOutput.addAtomicState(
                .active(
                    DrmAtomicOutputState.Active(
                        framebufferID: 1,
                        vrrEnabled: false,
                        cursor: nil)),
                into: &bb), "assemble-refuses-incomplete")
    }

    @Test func disabledStateIsComplete() {
        let output = Self.makeOutput()
        var builder = AtomicRequestBuilder()!
        #expect(output.addAtomicState(.disabled, into: &builder))

        func value(_ label: String) -> UInt64? {
            builder.entries.first { $0.label == label }?.value
        }
        #expect(value("connector.CRTC_ID") == 0)
        #expect(value("crtc.ACTIVE") == 0)
        #expect(value("crtc.MODE_ID") == 0)
        #expect(value("plane.FB_ID") == 0)
        #expect(value("plane.CRTC_ID") == 0)
        #expect(value("crtc.VRR_ENABLED") == 0)
        #expect(value("crtc.GAMMA_LUT") == 0)
        #expect(value("crtc.DEGAMMA_LUT") == 0)
        #expect(value("crtc.CTM") == 0)
    }

    @Test func retirementStopsPositionStoresWithoutConsumingThePrimaryFlip() {
        let output = Self.makeOutput()
        final class Buffer {}
        let cursor = Buffer()
        output.noteScanoutCommitAccepted(cookie: 1, retaining: Buffer(), cursor: cursor)
        #expect(!output.canMoveRetainedCursor)
        #expect(output.notePageFlipComplete(cookie: 1, crtc: 0))
        output.noteScanoutCommitAccepted(cookie: 2, retaining: Buffer(), cursor: cursor)
        #expect(output.canMoveRetainedCursor)
        let result = retireDrmOutputs([output]) { _ in .accepted }
        #expect(result == .draining)
        #expect(!output.canMoveRetainedCursor)
        #expect(output.pendingCookie == 2)
        #expect(output.notePageFlipComplete(cookie: 2, crtc: 0))
        #expect(output.lifecycleState == .drainingReady)
    }

    @Test func retirementWaitsForFlipAndRetriesKernelBusyWithoutReleasingOwner() {
        let output = Self.makeOutput()
        final class Owner {}
        var owner: Owner? = Owner()
        weak let retainedOwner = owner
        output.noteScanoutCommitAccepted(cookie: 1, retaining: owner!)
        owner = nil

        #expect(output.lifecycleState == .pageFlipPending)
        #expect(retainedOwner != nil)
        var commitCalls = 0
        let waiting = retireDrmOutputs([output]) { _ in
            commitCalls += 1
            return .accepted
        }
        #expect(waiting == .draining)
        #expect(commitCalls == 0)
        #expect(output.lifecycleState == .drainingPageFlip)
        #expect(retainedOwner != nil)

        #expect(output.notePageFlipComplete(cookie: 1, crtc: 0))
        #expect(!output.notePageFlipComplete(cookie: 1, crtc: 0), "duplicate completion is inert")
        #expect(output.lifecycleState == .drainingReady)
        #expect(retainedOwner != nil)

        let busy = retireDrmOutputs([output]) { _ in
            commitCalls += 1
            return .rejected(errno: EBUSY)
        }
        #expect(busy == .draining)
        #expect(commitCalls == 1)
        #expect(output.lifecycleState == .drainingReady)
        #expect(!output.lifecycleState.admitsScanoutCommit)
        #expect(output.active, "EBUSY keeps kernel scanout ownership live")
        #expect(retainedOwner != nil)

        let complete = retireDrmOutputs([output]) { _ in
            commitCalls += 1
            return .accepted
        }
        #expect(complete == .complete)
        #expect(commitCalls == 2)
        #expect(output.lifecycleState == .disabled)
        #expect(!output.active)
        #expect(retainedOwner == nil)
    }

    @Test func deviceWideRetirementWaitsForEveryOutputBeforeOneCommit() {
        final class Owner {}
        let first = Self.makeOutput()
        let second = Self.makeOutput()
        first.noteScanoutCommitAccepted(cookie: 1, retaining: Owner())
        second.noteScanoutCommitAccepted(cookie: 2, retaining: Owner())
        #expect(second.notePageFlipComplete(cookie: 2, crtc: 0))

        var commits = 0
        #expect(
            retireDrmOutputs([first, second]) { _ in
                commits += 1
                return .accepted
            } == .draining)
        #expect(commits == 0)
        #expect(first.lifecycleState == .drainingPageFlip)
        #expect(second.lifecycleState == .drainingReady)

        #expect(first.notePageFlipComplete(cookie: 1, crtc: 0))
        #expect(
            retireDrmOutputs([first, second]) { _ in
                commits += 1
                return .accepted
            } == .complete)
        #expect(commits == 1)
        #expect(first.lifecycleState == .disabled)
        #expect(second.lifecycleState == .disabled)
    }

    @Test func recoveryGating() {
        let output = Self.makeOutput()
        output.enterDegradedRecovery(nowNs: 1_000_000_000)
        #expect(!output.shouldAttemptRecovery(nowNs: 1_000_000_000), "recovery-not-due-yet")
        #expect(output.shouldAttemptRecovery(nowNs: 2_000_000_000), "recovery-due-when-idle")
        output.clearRecovery()
        #expect(output.recovery.isClear, "recovery-clear")
    }

    @Test func onlyTheExactCommitCanRotateAFrame() throws {
        let ids = DrmCommitIDs()
        let output = Self.makeOutput(ids: ids)
        let proposal = DrmOutput.Proposal(
            state: .init(framebufferID: 7, vrrEnabled: false), modeset: false,
            requiresTest: false)
        func accept(_ output: DrmOutput) throws -> UInt64 {
            let rc = output.submit(proposal, retaining: Frame(), cursor: nil) { _, _, _ in 0 }
            try #require(rc == 0)
            return try #require(output.pendingCookie)
        }
        var refused: UInt64?
        let rc = output.submit(proposal, retaining: Frame(), cursor: nil) { _, _, cookie in
            guard let cookie else { return 0 }
            refused = cookie
            return -EBUSY
        }
        #expect(rc == -EBUSY)
        #expect(output.pendingCookie == nil)
        let stale = try #require(refused)
        let first = try accept(output)
        #expect(!output.notePageFlipComplete(cookie: stale, crtc: 200))
        #expect(output.notePageFlipComplete(cookie: first, crtc: 200))
        let second = try accept(output)
        #expect(!output.notePageFlipComplete(cookie: first, crtc: 200))
        #expect(!output.notePageFlipComplete(cookie: second, crtc: 201))
        #expect(output.pageFlipPending)
        #expect(output.notePageFlipComplete(cookie: second, crtc: 0))
        let replacement = Self.makeOutput(ids: ids)
        let third = try accept(replacement)
        #expect(!replacement.notePageFlipComplete(cookie: second, crtc: 200))
        #expect(replacement.notePageFlipComplete(cookie: third, crtc: 200))
    }
}
