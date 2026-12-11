import NucleusSessionTestSupport
import Testing

/// Every suite that runs a session, nested here so they run one at a time:
/// their sessions share the test seat's virtual displays and input devices.
@Suite(.serialized, .timeLimit(.minutes(5)))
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
