import ControlProtocol
import Foundation
import SessionTestSupport
import Testing

extension SessionTests {
    /// Clients' GPU images reach the display through the compositor's
    /// imports of them. A trace of these runs gives the work behind each
    /// attachment: creation probes, images bound to imported memory, idle
    /// imports reused, wraps and descriptor duplicates, and the imports the
    /// device holds between them.
    @MainActor
    @Suite
    struct ClientImportTests {
        /// Native windows draw every frame into their pools of three
        /// explicit-sync images and attach each again in turn. Each frame
        /// moves a small marker across a dark window, so a reused image always
        /// carries new pixels and nothing flashes. Ten windows keep more idle
        /// images than the compositor holds imports for, so they evict each
        /// other's.
        @Test(arguments: [1, 10])
        func nativePoolsReattachTheirImages(windows: Int) async throws {
            let products = URL(fileURLWithPath: CommandLine.arguments[0])
                .deletingLastPathComponent()
            let frames = TestSession.measures ? 1200 : 30
            try await TestSession.run { session in
                let output = try #require(try session.outputs().first(where: \.enabled)?.id)
                var apps: [TestClient] = []
                for _ in 0..<max(1, windows / 2) {
                    apps.append(
                        try session.launch(
                            products.appendingPathComponent("LinuxHostFixtureApp").path,
                            environment: windows > 1
                                ? ["BITMEADOW_FIXTURE_SECOND_WINDOW": "1"] : [:]
                        ))
                }
                let names = windows > 1 ? ["first", "second"] : ["first"]
                let before = try #require(try session.frames().first { $0.output == output })
                let start = monotonicNS()
                let deadline = ContinuousClock.now + .seconds(60)
                @MainActor func drawn(_ app: TestClient, _ name: String) -> Bool {
                    app.log.split(separator: "\n").contains {
                        $0.hasPrefix("frame \(frames) ") && $0.contains(" window \(name) ")
                    }
                }
                while !apps.allSatisfy({ app in names.allSatisfy { drawn(app, $0) } }) {
                    try #require(
                        ContinuousClock.now < deadline,
                        "every window draws \(frames) frames: \(apps.map(\.log))")
                    try await Task.sleep(for: .milliseconds(50))
                }
                let after = try #require(try session.frames().first { $0.output == output })
                #expect(after.presentedFrames > before.presentedFrames)
                TestSession.report(
                    "Client imports native windows=\(windows) frames=\(frames) start_ns=\(start) end_ns=\(monotonicNS()) presented=\(after.presentedFrames - before.presentedFrames) missed=\(after.missedDeadlines - before.missedDeadlines)"
                )
                try reportCompositorUsage(session)
            }
        }

        /// One client attaches its two GPU images by turns, then another
        /// attaches an image allocated for each commit, which the compositor
        /// has never seen. Both draw one muted color throughout.
        @Test func reattachedAndFreshGPUImages() async throws {
            let (width, height) = TestSession.measures ? (3840, 2160) : (1280, 720)
            let commits = TestSession.measures ? 240 : 6
            try await TestSession.run { session in
                for fresh in [false, true] {
                    let shown = try await Self.commit(
                        commits, width: width, height: height, fresh: fresh, in: session)
                    // The client has gone with its socket.
                    while try session.windows().contains(where: { $0.id == shown }) {
                        try await Task.sleep(for: .milliseconds(20))
                    }
                }
                try reportCompositorUsage(session)
            }
        }

        /// Commit `commits` GPU images from a new client, which closes when
        /// this returns its window.
        private static func commit(
            _ commits: Int, width: Int, height: Int, fresh: Bool, in session: TestSession
        ) async throws -> UInt64 {
            let client = try DeliveryClient(
                session, width: width, height: height, verifyPixels: false, gpu: true,
                freshImages: fresh)
            let window = try await session.awaitWindow {
                $0.title == DeliveryClient.title && $0.focused && !$0.animating
            }
            let output = try #require(window.output)
            try await session.awaitQuiet(output)
            let before = try #require(try session.frames().first { $0.output == output })
            let start = monotonicNS()
            for _ in 0..<commits { _ = try client.present() }
            let after = try #require(try session.frames().first { $0.output == output })
            #expect(after.presentedFrames - before.presentedFrames >= UInt64(commits))
            TestSession.report(
                "Client imports gpu fresh=\(fresh) size=\(width)x\(height) commits=\(commits) start_ns=\(start) end_ns=\(monotonicNS()) missed=\(after.missedDeadlines - before.missedDeadlines)"
            )
            return window.id
        }
    }
}
