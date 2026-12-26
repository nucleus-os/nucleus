import CompositorDrmC
import FramePlanning
import Glibc
import Testing

@testable import CompositorRendererLinux
@testable import Renderer

// Pipe kernel ABI records through the same drain as live events.
@Suite struct DrmEventsTests {
    @Test func onlySampledGenerationsConstrainPresentation() {
        var bounds = PresentationBounds()
        let a = FrameContribution.direct(clientSurfaceID: 4, content: 2, width: 8, height: 8)
        let b = FrameContribution.direct(clientSurfaceID: 5, content: 1, width: 8, height: 8)
        #expect(bounds.earliestNs(for: [a, b]) == nil)
        bounds.include(clientSurfaceID: 4, content: 2, earliestNs: 20)
        bounds.include(clientSurfaceID: 5, content: 1, earliestNs: 30)
        #expect(bounds.earliestNs(for: [a]) == 20)
        #expect(bounds.earliestNs(for: [b, a]) == 30)
        var old = a
        old.content = 1
        #expect(bounds.earliestNs(for: [old]) == nil)
        old.content = nil
        #expect(bounds.earliestNs(for: [old]) == nil)
    }

    @Test func explicitBoundsExcludeOnlyPossiblyEarlyRefreshes() {
        let phase = ScanoutPhase(timestampNs: 0, image: .init(raster: 900, errorNs: 100))
        func wake(_ earliest: UInt64?, at now: UInt64) -> UInt64? {
            ScanoutPhase.deferUntil(
                earliestNs: earliest, now: now, phase: phase, refreshNs: 10_000_000)?.releaseNs
        }
        #expect(wake(nil, at: 1) == nil)
        #expect(wake(1, at: 1) == nil)
        #expect(wake(9_000_000, at: 5_000_000) == nil)
        #expect(wake(10_000_000, at: 5_000_000) == 10_000_000)
        #expect(wake(12_000_000, at: 5_000_000) == 10_006_100)
        #expect(wake(12_000_000, at: 10_006_100) == nil)
        #expect(wake(.max, at: 2_000_000_000) == .max)
        #expect(
            ScanoutPhase.deferUntil(
                earliestNs: 12_000_000, now: 5_000_000, phase: nil, refreshNs: 10_000_000)?
                .releaseNs
                == 12_000_000)
    }

    @Test func hardwareThresholdUsesTheExcludedRasterAndNeverWraps() {
        func delay(_ raster: UInt64, now: UInt64 = 102_000_000, due: UInt64 = 110_000_000)
            -> ScanoutPhase.Delay?
        {
            ScanoutPhase.deferUntil(
                earliestNs: due, now: now,
                phase: .init(timestampNs: 100_000_000, image: .init(raster: raster, errorNs: 100)),
                refreshNs: 8_333_333)
        }
        #expect(delay(50)?.submitNs == 102_333_333)
        #expect(delay(50)?.earliestPTimer == 8_833_383)
        #expect(delay(.max)?.earliestPTimer == nil)
        #expect(delay(.max)?.releaseNs == 108_338_433)
        #expect(delay(50, now: 108_000_000)?.earliestPTimer == nil)
        #expect(delay(50, due: 108_333_334)?.earliestPTimer == nil)
    }

    private func flip(_ id: UInt64, variable: Bool = false) -> ScanoutFlip {
        ScanoutFlip(
            outputID: 1, outputGeneration: 2, submissionID: id, frameSerial: nil,
            time: .init(timestampNs: 10, sequence: id, refreshCount: 99),
            variableRefresh: variable, acceptedNs: 8, renderCompleteNs: 12, cursor: nil)
    }

    private func projection(_ id: UInt64, _ active: UInt64) -> nucleus_drm_image {
        var image = nucleus_drm_image()
        image.cookie = id
        image.status = 1
        image.active_ns = active
        image.error_ns = 3
        image.raster = 123
        return image
    }

    @Test func feedbackWaitsForBothCompletionAndTheEndOfUncertainty() {
        var queue = DrmVisibility()
        var times: [ScanoutFlip.Time] = []
        func record(_ report: DisplayReport) {
            if case .visible(_, let time) = report { times.append(time) }
        }
        queue.request(1, covered: false)
        queue.observe(projection(1, 20), now: 13)
        let early = queue.drain(now: 14, report: record)
        #expect(early == nil)
        queue.complete(flip(1), receipt: 15)
        let wake = queue.drain(now: 22, report: record)
        #expect(wake == 23)
        #expect(times.isEmpty)
        queue.drain(now: 23, report: record)
        #expect(times.map(\.timestampNs) == [20])
        #expect(times.first?.refreshCount == nil)
        #expect(times.first?.isVblank == true)
        #expect(times.first?.image == .init(raster: 123, errorNs: 3))
    }

    @Test func idleSequenceCannotDisplaceFreshImagePhase() {
        let primary = ScanoutPhase(timestampNs: 10, image: .init(raster: 100, errorNs: 1))
        #expect(!ScanoutPhase(timestampNs: 11).supersedes(primary))
        #expect(primary.supersedes(ScanoutPhase(timestampNs: 10)))
        #expect(!primary.supersedes(ScanoutPhase(timestampNs: 11)))
        let idle = 11 + PlaneCursor.gridLifetimeNs
        #expect(!primary.current(at: idle))
        #expect(ScanoutPhase(timestampNs: idle).supersedes(primary))
    }

    @Test func missingImageCannotOvertakeOrStrandLaterFeedback() {
        var queue = DrmVisibility()
        var order: [UInt64] = []
        var times: [ScanoutFlip.Time] = []
        func record(_ report: DisplayReport) {
            switch report {
            case .visible(let flip, let time):
                times.append(time)
                order.append(flip.submissionID)
            case .cursorFlipped(_, _, let time, _): order.append(time.sequence)
            default: Issue.record("unexpected report")
            }
        }
        queue.request(1, covered: false)
        queue.complete(flip(1), receipt: 15)
        queue.cursor(
            .cursorFlipped(outputID: 1, generation: 2, time: flip(2).time, place: nil),
            now: 16, report: record)
        queue.request(3, covered: false)
        queue.complete(flip(3), receipt: 30)
        queue.observe(projection(3, 35), now: 32)
        let deadline = queue.drain(now: 40, report: record)
        #expect(deadline == 50_000_015)
        #expect(order.isEmpty)
        queue.drain(now: 50_000_015, report: record)
        queue.observe(projection(1, 18), now: 50_000_016)
        queue.drain(now: 50_000_017, report: record)
        #expect(order == [1, 2, 3])
        #expect(times.map(\.timestampNs) == [15, 35])
        #expect(times.map(\.isVblank) == [false, true])
    }

    @Test func primaryEvidenceAppliesOnlyToUncoveredFixedRefreshFrames() {
        var queue = DrmVisibility()
        var times: [ScanoutFlip.Time] = []
        func record(_ report: DisplayReport) {
            if case .visible(_, let time) = report { times.append(time) }
        }
        // The first direct frame waits for a late observation. Neither the
        // early overlay result nor the late VRR result can qualify behind it.
        queue.request(1, covered: false)
        queue.complete(flip(1), receipt: 15)
        queue.request(2, covered: true)
        queue.observe(projection(2, 31), now: 25)
        queue.complete(flip(2), receipt: 28)
        queue.request(3, covered: false)
        queue.complete(flip(3, variable: true), receipt: 40)
        queue.observe(projection(3, 42), now: 41)
        queue.drain(now: 45, report: record)
        #expect(times.isEmpty)
        queue.observe(projection(1, 20), now: 46)
        queue.drain(now: 46, report: record)
        #expect(times.map(\.timestampNs) == [20, 28, 40])
        #expect(times.map(\.isVblank) == [true, false, false])
        #expect(times.allSatisfy { $0.refreshCount == nil })
    }

    @Test func pressureRetirementAndInvalidTimeUseReceiptOnly() {
        var queue = DrmVisibility()
        var times: [ScanoutFlip.Time] = []
        func record(_ report: DisplayReport) {
            if case .visible(_, let time) = report { times.append(time) }
        }
        for id in UInt64(1)...10 {
            queue.request(id, covered: false)
            queue.complete(flip(id), receipt: 20 + id)
            queue.drain(now: 20 + id, report: record)
        }
        #expect(times.count == 3)
        queue.observe(projection(4, .max), now: 31)
        queue.observe(projection(5, 10), now: 31)
        queue.drain(now: 31, report: record)
        #expect(times.count == 5)
        queue.observe(projection(6, 33), now: 32)
        queue.drain(now: 32, retiring: true, report: record)
        #expect(times.map(\.timestampNs) == Array(21...30))
        #expect(times.allSatisfy { !$0.isVblank && $0.refreshCount == nil })
    }

    @Test func observationDoesNotConsumeTheFlipOrTrustMalformedRecords() throws {
        var ends = [Int32](repeating: -1, count: 2)
        try #require(unsafe pipe(&ends) == 0)
        defer {
            _ = close(ends[0])
            _ = close(ends[1])
        }
        var image = nucleus_drm_image()
        let size = MemoryLayout<nucleus_drm_image>.size
        image.base.type = NUCLEUS_DRM_IMAGE
        image.base.length = UInt32(size)
        image.cookie = 0x1_0000_0002
        image.status = 2
        var flip = drm_event_vblank()
        let length = MemoryLayout<drm_event_vblank>.size
        flip.base.type = UInt32(DRM_EVENT_FLIP_COMPLETE)
        flip.base.length = UInt32(length)
        flip.user_data = image.cookie
        for early in [true, false] {
            if early { try #require(unsafe write(ends[1], &image, size) == size) }
            try #require(unsafe write(ends[1], &flip, length) == length)
            if !early { try #require(unsafe write(ends[1], &image, size) == size) }
            var result = nucleus_drm_image()
            let rc = unsafe nucleus_drm_handle_event(
                ends[0],
                { owner, id, _, _, _ in
                    guard let owner = unsafe owner else { return }
                    unsafe owner.assumingMemoryBound(to: nucleus_drm_image.self).pointee.raster = id
                }, &result,
                { owner, record in
                    guard let owner = unsafe owner else { return }
                    let p = unsafe owner.assumingMemoryBound(to: nucleus_drm_image.self)
                    unsafe p.pointee.cookie = record.cookie
                    unsafe p.pointee.status = record.status
                }, nil)
            #expect(rc == 0)
            #expect(result.raster == image.cookie)
            #expect(result.cookie == image.cookie)
            #expect(result.status == 2)
        }
        for invalid in [0, 7, size + 1] {
            image.base.length = UInt32(invalid)
            try #require(unsafe write(ends[1], &image, size) == size)
            let rc = nucleus_drm_handle_event(ends[0], nil, nil, nil, nil)
            #expect(rc == -1)
        }
    }

    @Test func imageResultsRemainBoundedAndIndependentAcrossCompletions() {
        var requests = DrmImageRequests()
        var result = nucleus_drm_image()
        result.crtc = 200
        result.status = 2
        func room(_ now: UInt64) -> Bool { requests.hasRoom(now: now) }
        func receive(_ now: UInt64, crtc: UInt32 = 200) -> Bool {
            requests.receive(result, crtc: crtc, now: now)
        }
        for id: UInt64 in 1...6 {
            #expect(room(id))
            requests.accepted(id, now: id)
        }
        #expect(!room(7))
        result.cookie = 6
        #expect(!receive(8, crtc: 201))
        #expect(receive(8))
        #expect(!receive(8))
        result.cookie = 1
        result.status = 1
        #expect(!receive(9))
        result.changed = 1
        result.observed = 1
        result.begun = 10
        result.raster = 11
        result.active_ns = 12
        #expect(receive(9))
        result.cookie = 2
        #expect(!receive(100_000_002))
        #expect(requests.requested == 6)
        #expect(requests.noStart == 1)
        #expect(requests.projected == 1)
        #expect(requests.expired == 1)
        #expect(requests.outstanding == 3)
        #expect(room(100_000_010))
        result.cookie = 3
        #expect(!receive(100_000_011))
        #expect(requests.expired == 4)
        #expect(requests.outstanding == 0)
    }

    @Test func sequenceDispatchKeepsTheFullCookieAndTimestamp() throws {
        var ends = [Int32](repeating: -1, count: 2)
        try #require(unsafe pipe(&ends) == 0)
        defer {
            _ = close(ends[0])
            _ = close(ends[1])
        }
        var event = drm_event_crtc_sequence()
        let size = MemoryLayout<drm_event_crtc_sequence>.size
        event.base.type = UInt32(DRM_EVENT_CRTC_SEQUENCE)
        event.base.length = UInt32(size)
        event.user_data = 0x1_0000_0001
        event.sequence = 0x2_0000_0002
        event.time_ns = 12_345_678_901
        let sent = unsafe write(ends[1], &event, size)
        try #require(sent == size)
        var received = drm_event_crtc_sequence()
        // The reader borrows the stack destination only for this synchronous call.
        let rc = unsafe nucleus_drm_handle_event(ends[0], nil, &received, nil) {
            destination, cookie, sequence, time in
            guard let destination = unsafe destination else { return }
            let value = unsafe destination.assumingMemoryBound(to: drm_event_crtc_sequence.self)
            unsafe value.pointee.user_data = cookie
            unsafe value.pointee.sequence = sequence
            unsafe value.pointee.time_ns = Int64(time)
        }
        #expect(rc == 0)
        #expect(received.user_data == event.user_data)
        #expect(received.sequence == event.sequence)
        #expect(received.time_ns == event.time_ns)
    }

    @Test func continuousDemandRenewsExpiredPhaseWithoutPolling() {
        var state = DrmRefreshRequest()
        let lifetime = PlaneCursor.gridLifetimeNs
        var requests = 0
        func demand(_ now: UInt64, phase: UInt64?) {
            state.demand(nowNs: now, phaseNs: phase, cookie: now) {
                requests += 1
                return nil
            }
        }
        demand(1, phase: nil)
        demand(lifetime, phase: 100)
        demand(lifetime + 100, phase: 100)
        #expect(requests == 1)
        demand(lifetime + 101, phase: 100)
        demand(lifetime + 102, phase: 100)
        #expect(requests == 2)
        demand(2 * lifetime + 102, phase: 2 * lifetime)
        #expect(requests == 2)
    }

    @Test func lostReplyExpiresWithoutCreditForAnIdleCountJump() {
        var state = DrmRefreshRequest()
        var requests = 0
        func queue() -> UInt64? {
            requests += 1
            return 700
        }
        state.demand(nowNs: 100, cookie: 1, queue: queue)
        state.demand(nowNs: 102, cookie: 2, queue: queue)
        #expect(requests == 1)
        let now = PlaneCursor.gridLifetimeNs + 103
        state.demand(nowNs: now, cookie: 3, queue: queue)
        #expect(requests == 2)
        func reply(_ cookie: UInt64) -> UInt64? {
            state.receive(
                cookie: cookie, sequence: 2_100, timestampNs: now + 5, nowNs: now + 7,
                refreshNs: 10, blankNs: 0)
        }
        #expect(reply(1) == nil)
        #expect(reply(3) == now + 5)
        #expect(reply(3) == nil)
        state.demand(nowNs: now + 9, cookie: 4, queue: queue)
        #expect(requests == 2)
    }

    @Test func earlyReplyIsBoundedByVerticalBlank() {
        for lead in [UInt64(281_498), 333_333, 333_334] {
            var state = DrmRefreshRequest()
            state.demand(nowNs: 1, cookie: 42) { 12 }
            let stamp = 4_000_000 + lead
            let estimate = state.receive(
                cookie: 42, sequence: 12, timestampNs: stamp, nowNs: 4_000_000,
                refreshNs: 8_333_333, blankNs: 333_333)
            #expect(estimate == (lead <= 333_333 ? stamp : nil))
        }
    }

    @Test func staleOrUnusableReferenceNeverRetriesInsideTheBurst() {
        for (sequence, stamp, receipt) in [
            (UInt64(0), UInt64(102), UInt64(103)), (6, 102, 103), (7, 99, 103),
            (7, 104, 103), (7, 101, 111), (7, 119, 121),
        ] {
            var state = DrmRefreshRequest()
            state.demand(nowNs: 100, cookie: 1) { 7 }
            let result = state.receive(
                cookie: 1, sequence: sequence, timestampNs: stamp, nowNs: receipt,
                refreshNs: 10, blankNs: 0)
            #expect(result == nil)
            state.demand(nowNs: 123, cookie: 2) { 8 }
            #expect(state.pending == nil)
        }
        var unsupported = DrmRefreshRequest()
        unsupported.demand(nowNs: 1, cookie: 1) { nil }
        unsupported.demand(nowNs: 2, cookie: 2) { 7 }
        #expect(unsupported.pending == nil)
    }

    @Test func flipDispatchKeepsTheFullCommitID() throws {
        var ends = [Int32](repeating: -1, count: 2)
        try #require(unsafe pipe(&ends) == 0)
        defer {
            _ = close(ends[0])
            _ = close(ends[1])
        }
        var event = drm_event_vblank()
        let size = MemoryLayout<drm_event_vblank>.size
        event.base.type = UInt32(DRM_EVENT_FLIP_COMPLETE)
        event.base.length = UInt32(size)
        event.user_data = 0x1_0000_0002
        event.sequence = 97
        event.crtc_id = 200
        event.tv_sec = 12
        event.tv_usec = 345
        let sent = unsafe write(ends[1], &event, size)
        try #require(sent == size)
        var received = drm_event_vblank()
        // Only this synchronous drain borrows the stack record.
        let rc = unsafe nucleus_drm_handle_event(
            ends[0],
            { owner, cookie, time, sequence, crtc in
                guard let owner = unsafe owner else { return }
                let value = unsafe owner.assumingMemoryBound(to: drm_event_vblank.self)
                unsafe value.pointee.user_data = cookie
                unsafe value.pointee.sequence = sequence
                unsafe value.pointee.crtc_id = crtc
                unsafe value.pointee.tv_sec = UInt32(time / 1_000_000_000)
                unsafe value.pointee.tv_usec = UInt32(time % 1_000_000_000 / 1_000)
            }, &received, nil, nil)
        #expect(rc == 0)
        #expect(received.user_data == event.user_data)
        #expect(received.sequence == event.sequence)
        #expect(received.crtc_id == event.crtc_id)
        #expect(received.tv_sec == event.tv_sec)
        #expect(received.tv_usec == event.tv_usec)
    }
}
