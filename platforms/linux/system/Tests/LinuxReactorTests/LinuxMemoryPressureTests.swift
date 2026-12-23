import Foundation
import Glibc
import Testing

@testable import LinuxReactor

/// A kernel booted without pressure information has nothing to test.
private let hasPressureInformation = unsafe access("/proc/pressure/memory", W_OK) == 0

@Suite @MainActor struct LinuxMemoryPressureTests {
    @Test func aKernelWithoutPressureInformationHasNoSource() {
        #expect(LinuxMemoryPressure(path: "/nonexistent/memory") == nil)
    }

    /// The kernel accepts the trigger from a program without privileges.
    @Test(.enabled(if: hasPressureInformation))
    func theKernelTakesTheTrigger() throws {
        let source = try #require(LinuxMemoryPressure())
        var poll = pollfd(fd: source.fileDescriptor, events: source.pollEvents, revents: 0)
        #expect(unsafe Glibc.poll(&poll, 1, 0) >= 0)
        #expect(poll.revents & Int16(POLLERR | POLLNVAL) == 0)
    }

    @Test(.enabled(if: hasPressureInformation))
    func aLostSourceLeavesTheReactor() throws {
        let source = try #require(LinuxMemoryPressure())
        source.transportDidFail(operation: "poll")
        #expect(source.fileDescriptor < 0)
    }
}
