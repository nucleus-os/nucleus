import CompositorDisplayPlanning
import CompositorDrmC
import RenderModel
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
        let image = ImageTime(activeNs: 0, raster: 900, errorNs: 100)
        func wake(_ earliest: UInt64?, at now: UInt64) -> UInt64? {
            ImageTime.deferUntil(
                earliestNs: earliest, now: now, image: image, refreshNs: 10_000_000)?.releaseNs
        }
        #expect(wake(nil, at: 1) == nil)
        #expect(wake(1, at: 1) == nil)
        #expect(wake(9_000_000, at: 5_000_000) == nil)
        #expect(wake(10_000_000, at: 5_000_000) == 10_000_000)
        #expect(wake(12_000_000, at: 5_000_000) == 10_006_100)
        #expect(wake(12_000_000, at: 10_006_100) == nil)
        #expect(wake(.max, at: 2_000_000_000) == .max)
        #expect(
            ImageTime.deferUntil(
                earliestNs: 12_000_000, now: 5_000_000, image: nil, refreshNs: 10_000_000)?
                .releaseNs
                == 12_000_000)
    }

    @Test func hardwareThresholdUsesTheExcludedRasterAndNeverWraps() {
        func delay(_ raster: UInt64, now: UInt64 = 102_000_000, due: UInt64 = 110_000_000)
            -> ImageTime.Delay?
        {
            ImageTime.deferUntil(
                earliestNs: due, now: now,
                image: ImageTime(activeNs: 100_000_000, raster: raster, errorNs: 100),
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
            id: .init(outputID: 1, outputGeneration: 2, serial: id), frameSerial: nil,
            time: .init(timestampNs: 10, sequence: id, refreshCount: 99),
            timeline: RefreshTimeline(refreshNs: 8_333_333, isVariable: variable),
            offeredNs: 7, commitStartNs: 7, acceptedNs: 8, renderCompleteNs: 12, cursor: nil)
    }

    @Test func commitWorkExcludesWaitingAndWorkAlreadyTimed() {
        func work(_ drawn: UInt64?) -> UInt64 {
            let sample = flip(1)
            return ScanoutFlip(
                id: sample.id, frameSerial: nil, time: sample.time, timeline: sample.timeline,
                offeredNs: 10, commitStartNs: 90, acceptedNs: 95, renderCompleteNs: drawn,
                cursor: nil
            ).commitWorkNs
        }
        #expect(work(nil) == 5)
        #expect(work(20) == 5)
        #expect(work(93) == 2)
        #expect(work(97) == 0)
    }

    private func projection(_ id: UInt64, _ active: UInt64) -> bitmeadow_drm_image {
        var image = bitmeadow_drm_image()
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
        #expect(times.first?.image == ImageTime(activeNs: 20, raster: 123, errorNs: 3))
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
            case .cursorFlipped(_, _, let time, _, _): order.append(time.sequence)
            default: Issue.record("unexpected report")
            }
        }
        queue.request(1, covered: false)
        queue.complete(flip(1), receipt: 15)
        queue.cursor(
            .cursorFlipped(
                outputID: 1, generation: 2, time: flip(2).time, timeline: flip(2).timeline,
                place: nil),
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
        var image = bitmeadow_drm_image()
        let size = MemoryLayout<bitmeadow_drm_image>.size
        image.base.type = BITMEADOW_DRM_IMAGE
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
            var result = bitmeadow_drm_image()
            let rc = unsafe bitmeadow_drm_handle_event(
                ends[0],
                { owner, id, _, _, _ in
                    guard let owner = unsafe owner else { return }
                    unsafe owner.assumingMemoryBound(to: bitmeadow_drm_image.self).pointee.raster =
                        id
                }, &result,
                { owner, record in
                    guard let owner = unsafe owner else { return }
                    let p = unsafe owner.assumingMemoryBound(to: bitmeadow_drm_image.self)
                    unsafe p.pointee.cookie = record.cookie
                    unsafe p.pointee.status = record.status
                })
            #expect(rc == 0)
            #expect(result.raster == image.cookie)
            #expect(result.cookie == image.cookie)
            #expect(result.status == 2)
        }
        for invalid in [0, 7, size + 1] {
            image.base.length = UInt32(invalid)
            try #require(unsafe write(ends[1], &image, size) == size)
            let rc = bitmeadow_drm_handle_event(ends[0], nil, nil, nil)
            #expect(rc == -1)
        }
    }

    @Test func imageResultsRemainBoundedAndIndependentAcrossCompletions() {
        var requests = DrmImageRequests()
        var result = bitmeadow_drm_image()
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
        let rc = unsafe bitmeadow_drm_handle_event(
            ends[0],
            { owner, cookie, time, sequence, crtc in
                guard let owner = unsafe owner else { return }
                let value = unsafe owner.assumingMemoryBound(to: drm_event_vblank.self)
                unsafe value.pointee.user_data = cookie
                unsafe value.pointee.sequence = sequence
                unsafe value.pointee.crtc_id = crtc
                unsafe value.pointee.tv_sec = UInt32(time / 1_000_000_000)
                unsafe value.pointee.tv_usec = UInt32(time % 1_000_000_000 / 1_000)
            }, &received, nil)
        #expect(rc == 0)
        #expect(received.user_data == event.user_data)
        #expect(received.sequence == event.sequence)
        #expect(received.crtc_id == event.crtc_id)
        #expect(received.tv_sec == event.tv_sec)
        #expect(received.tv_usec == event.tv_usec)
    }
}
