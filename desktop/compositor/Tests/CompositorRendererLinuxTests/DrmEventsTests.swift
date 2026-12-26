import CompositorDrmC
import Glibc
import Testing

@testable import CompositorRendererLinux
@testable import Renderer

// Pipe the kernel ABI records through the same libdrm drain as live events.
@Suite struct DrmEventsTests {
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
        // libdrm borrows the stack destination only for this synchronous call.
        let rc = unsafe nucleus_drm_handle_event(ends[0], nil, &received) {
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

    @Test func oneRequestPerBurstAndNoCreditForAnIdleCountJump() {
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
            }, &received, nil)
        #expect(rc == 0)
        #expect(received.user_data == event.user_data)
        #expect(received.sequence == event.sequence)
        #expect(received.crtc_id == event.crtc_id)
        #expect(received.tv_sec == event.tv_sec)
        #expect(received.tv_usec == event.tv_usec)
    }
}
