import Testing

/// Every suite that runs a session, nested here so they run one at a time:
/// their sessions share the test seat's virtual displays and input devices.
@Suite(.serialized, .timeLimit(.minutes(5)))
struct SessionTests {}
