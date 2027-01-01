import Foundation
import Glibc
import SessionTestSupport
import Testing

/// Every suite that runs a session, nested here so a process runs them one at
/// a time: their sessions share its test seat's virtual displays and input
/// devices. The processes on the other test seats run the rest.
@Suite(.serialized, SharedAcrossSeats(), .timeLimit(.minutes(5)))
struct SessionTests {}

/// The tiers a session test runs on, which each test or suite declares; a
/// test that declares none runs on both. The KMS tier proves behavior on the
/// test seat's virtual displays, where captures are cheap. The seat tier
/// takes over the machine's display, so it runs only what needs real
/// hardware: its connectors, VT switching, scanout, and the refresh it
/// paces to.
extension Trait where Self == ConditionTrait {
    /// Runs only on the test seat's virtual displays.
    static var kmsTier: Self {
        .enabled(if: TestSession.tier == .kms, "runs on the test seat's virtual displays")
    }

    /// Runs only on the machine's own seat.
    static var seatTier: Self {
        .enabled(if: TestSession.tier == .seat, "runs on the machine's own seat")
    }
}

/// Runs each test case on one of the processes a lane starts, one to a test
/// seat, whichever comes to it first. Every process goes through the cases in
/// the same order, one at a time, so the nth case of a test is the same case
/// in all of them. A process alone runs every case.
struct SharedAcrossSeats: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    @MainActor private static var reached: [String: Int] = [:]

    func provideScope(
        for test: Test, testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        if let claims = ProcessInfo.processInfo.environment["BITMEADOW_TEST_CLAIMS"] {
            let name = "\(test.id)"
            let turn = await MainActor.run {
                Self.reached[name, default: 0] += 1
                return Self.reached[name]!
            }
            let file = name.replacingOccurrences(of: "/", with: "|").suffix(200)
            let descriptor = unsafe open(
                "\(claims)/\(file)#\(turn)", O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else {
                guard errno == EEXIST else {
                    throw TestSessionFailure("cannot claim \(name): errno \(errno)")
                }
                try Test.cancel("runs on another test seat")
            }
            close(descriptor)
        }
        try await function()
    }
}
