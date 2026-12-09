import Testing

@testable import ColliderCLI

/// A failed task's stage log yields each failing test once, with where it
/// failed and why, so the annotation can be posted as the task fails.
@Test func stageLogsYieldEachFailingTestIssue() {
    let log = """
        ◇ Test aLongPress() started.
        ✘ Test aLongPress() recorded an issue at GestureTests.swift:41:9: Expectation failed: (count → 0) == 1
        ✘ Test aLongPress() recorded an issue at GestureTests.swift:41:9: Expectation failed: (count → 0) == 1
        ✘ Test frames(coalesce:) recorded an issue at AnimationTests.swift:7:3: Caught error: timeout
        ✘ Test aLongPress() failed after 0.2 seconds with 1 issue.
        """
    #expect(
        TestIssue.parse(log) == [
            TestIssue(
                test: "aLongPress()", location: "GestureTests.swift:41:9",
                message: "Expectation failed: (count → 0) == 1"),
            TestIssue(
                test: "frames(coalesce:)", location: "AnimationTests.swift:7:3",
                message: "Caught error: timeout"),
        ])
}
