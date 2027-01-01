import Glibc
import BitmeadowSessionProtocol
import Testing

@Suite struct SessionReadinessTests {
    @Test func typedConfigurationRoundTripsBinaryAndHexEncoding() throws {
        let expected = try SessionConfiguration(
            outputScale: 1.75,
            enableVulkanValidation: true,
            traceProtocol: true,
            traceDrmDemand: true,
            displayDevicePaths: ["/dev/dri/card0", "/dev/dri/card3"],
            renderDevicePath: "/dev/dri/renderD129",
            seat: "seat-bitmeadow-test",
            wallpaperPath: "~/Pictures/wallpaper.jpeg",
            xwaylandExecutablePath: "/usr/bin/Xwayland")
        #expect(try SessionConfiguration(encoded: expected.encoded) == expected)
        let defaults = try SessionConfiguration(encoded: SessionConfiguration.defaults.encoded)
        #expect(defaults.seat == "seat0")
        #expect(defaults.displayDevicePaths.isEmpty)
        let one = try SessionConfiguration(displayDevicePaths: ["/dev/dri/card1"])
        #expect(
            try SessionConfiguration(encoded: one.encoded).displayDevicePaths == ["/dev/dri/card1"])
    }

    @Test func typedConfigurationRejectsInvalidValuesAndBytes() throws {
        #expect(throws: SessionConfigurationFailure.self) {
            _ = try SessionConfiguration(outputScale: 0)
        }
        #expect(throws: SessionConfigurationFailure.self) {
            _ = try SessionConfiguration(renderDevicePath: "renderD129")
        }
        for paths in [["card0"], ["/dev/dri/card0", ""], ["/dev/dri/card0\0/dev/dri/card1"]] {
            #expect(throws: SessionConfigurationFailure.self) {
                _ = try SessionConfiguration(displayDevicePaths: paths)
            }
        }
        for seat in ["", "bitmeadow-test", "seat/0", "seat 1"] {
            #expect(throws: SessionConfigurationFailure.self) {
                _ = try SessionConfiguration(seat: seat)
            }
        }
        let truncated = try SessionConfiguration(seat: "seat-bitmeadow-test").encoded.dropLast()
        #expect(throws: SessionConfigurationFailure.self) {
            _ = try SessionConfiguration(encoded: Array(truncated))
        }
        #expect(throws: SessionConfigurationFailure.self) {
            _ = try SessionConfiguration(encoded: [1, 2, 3])
        }
        var unknownFlags = SessionConfiguration.defaults.encoded
        unknownFlags[6] |= 1 << 7
        #expect(throws: SessionConfigurationFailure.self) {
            _ = try SessionConfiguration(encoded: unknownFlags)
        }
        #expect(throws: SessionConfigurationFailure.self) {
            _ = try SessionConfiguration.inherited(arguments: [
                "fixture",
                SessionConfiguration.descriptorArgument, "7",
                SessionConfiguration.descriptorArgument, "8",
            ])
        }
        #expect(throws: SessionReadinessFailure.self) {
            _ = try SessionProcessRole.inherited(arguments: [
                "fixture",
                SessionProcessRole.argument, "1",
                SessionProcessRole.argument, "2",
            ])
        }
    }

    @Test func childReadsConfigurationFromItsInheritedDescriptor() throws {
        let expected = try SessionConfiguration(
            outputScale: 2,
            wallpaperPath: "/tmp/wallpaper.jpeg")
        let descriptors = try SessionChannel.socketPair()
        let bytes = expected.encoded
        try SessionChannel.send(bytes, to: descriptors.1)
        close(descriptors.1)

        let decoded = try SessionConfiguration.inherited(arguments: [
            "fixture",
            SessionConfiguration.descriptorArgument,
            String(descriptors.0),
        ])
        #expect(decoded == expected)
    }

    @Test func messageRoundTripsEveryField() throws {
        let expected = SessionReadinessMessage(
            role: .supervisor,
            milestone: .failed,
            detail: -73)
        #expect(SessionReadinessMessage(encoded: expected.encoded) == expected)
    }

    @Test func decoderRejectsWrongSizeAndMagic() {
        #expect(SessionReadinessMessage(encoded: []) == nil)
        var corrupt = SessionReadinessMessage(
            role: .shell,
            milestone: .shellReady
        ).encoded
        corrupt[0] ^= 0xff
        #expect(SessionReadinessMessage(encoded: corrupt) == nil)
    }

    @Test func reporterSendsOneTypedPacketAndClosesItsChannel() throws {
        let descriptors = try SessionChannel.socketPair()
        defer { _ = close(descriptors.0) }
        let reporter = SessionReadinessReporter(
            role: .compositor, descriptor: descriptors.1)
        try reporter.reportCompositorReady(x11Display: 3)

        let bytes = try SessionChannel.receive(
            from: descriptors.0,
            maximumBytes: SessionReadinessMessage.encodedSize)
        let message = SessionReadinessMessage(encoded: bytes)
        #expect(message?.role == .compositor && message?.milestone == .compositorReady)
        #expect(message?.x11Display == 3)
        // The channel is one-shot.
        #expect(throws: SessionReadinessFailure.self) { try reporter.report(.compositorReady) }
    }

    @Test func aCompositorReadyWithoutXwaylandNamesNoDisplay() throws {
        let descriptors = try SessionChannel.socketPair()
        defer { _ = close(descriptors.0) }
        try SessionReadinessReporter(role: .compositor, descriptor: descriptors.1)
            .report(.compositorReady)
        let bytes = try SessionChannel.receive(
            from: descriptors.0, maximumBytes: SessionReadinessMessage.encodedSize)
        let message = try #require(SessionReadinessMessage(encoded: bytes))
        #expect(message.milestone == .compositorReady && message.x11Display == nil)
    }
}
