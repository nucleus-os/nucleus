import BitmeadowGraphics
import Layers
import RenderHost
import RenderModel
import Testing

@testable import AppHostBundle

@MainActor
@Suite struct PaintContentRegistrationBoundaryTests {
    private func makeBoundary() -> (
        host: SwiftResourceHost,
        registrar: any PaintContentRegistrar
    ) {
        let host = SwiftResourceHost()
        let bundle = BitmeadowAppHostBundle(resourceHost: host)
        return (host, bundle.paintContentRegistrar)
    }

    private func register(
        _ commands: [PaintCommand],
        payload: [UInt8],
        anchor: PaintAnchor? = nil,
        resources: [any AnyObject & Sendable] = [],
        at boundary: (
            host: SwiftResourceHost,
            registrar: any PaintContentRegistrar
        )
    ) throws -> UInt64 {
        try boundary.registrar.register(
            resourceHostHandle: boundary.host.identity.rawValue,
            width: 64,
            height: 32,
            commands: commands,
            payload: payload,
            anchor: anchor,
            resources: resources)
    }

    /// Only one text command has ink that each layer can place by an anchor.
    @Test func anAnchorIsKeptForASingleTextCommandOnly() throws {
        let boundary = makeBoundary()
        let text = PaintCommand(kind: .textLayout, w: 40, h: 10, textLayoutHandle: 7)
        let centered = PaintAnchor(unit: 0.5, offset: -20)
        let handle = try register([text], payload: [], anchor: centered, at: boundary)
        let contents = boundary.host.paintContents
        #expect(contents.content(PaintContentHandle(raw: handle))?.anchor == centered)
        let plain = try register([text], payload: [], at: boundary)
        #expect(try #require(contents.content(PaintContentHandle(raw: plain))).anchor == nil)
        #expect(throws: PaintContentRegistrationError.invalidArgument) {
            _ = try register([text, text], payload: [], anchor: centered, at: boundary)
        }
        #expect(throws: PaintContentRegistrationError.invalidArgument) {
            _ = try register(
                [PaintCommand(kind: .rect)], payload: [], anchor: centered, at: boundary)
        }
        #expect(throws: PaintContentRegistrationError.invalidArgument) {
            _ = try register(
                [text], payload: [], anchor: PaintAnchor(unit: 1.5, offset: 0), at: boundary)
        }
    }

    @Test func emptyAndPopulatedPayloadsRoundTripExactly() throws {
        let boundary = makeBoundary()
        let emptyCommand = PaintCommand(kind: .rect)
        let emptyHandle = try register(
            [emptyCommand], payload: [], at: boundary)
        let empty = boundary.host.paintContents.content(
            PaintContentHandle(raw: emptyHandle))
        #expect(empty?.commands == [emptyCommand])
        #expect(empty?.payload == [])

        let payload = Array(UInt8.min...UInt8.max)
        let populatedCommand = PaintCommand(
            kind: .path, payloadOffset: 0,
            payloadLength: UInt32(payload.count))
        let populatedHandle = try register(
            [populatedCommand], payload: payload, at: boundary)
        let populated = boundary.host.paintContents.content(
            PaintContentHandle(raw: populatedHandle))
        #expect(populated?.commands == [populatedCommand])
        #expect(populated?.payload == payload)
    }

    @Test func layerContentOwnsItsRegisteredResourceThroughCommitAndTeardown() throws {
        let host = SwiftResourceHost()
        do {
            let bundle = BitmeadowAppHostBundle(resourceHost: host)
            let sink = RenderCommitSink(
                store: RetainedTreeStore(resourceHost: host),
                resourceHost: host,
                runtimeHost: bundle.layersHost)
            let context = try Layers.Context(
                id: Layers.ContextID(rawValue: 812),
                commitSink: sink)

            var creation = Layers.LayerTransaction(context: context)
            let layer = creation.createLayer()
            try creation.setPaintCommands(
                [PaintCommand(kind: .rect)],
                width: 16,
                height: 16,
                for: layer)
            try creation.insert(layer)
            try creation.commit()
            #expect(host.paintContents.count == 1)

            var removal = Layers.LayerTransaction(context: context)
            try removal.remove(layer)
            try removal.commit()
        }
        #expect(host.paintContents.count == 0)
    }

    /// The host holds the recording it was given, not a copy of it.
    @Test func aRegisteredRecordingIsRetainedNotCopied() throws {
        let boundary = makeBoundary()
        let payload = [UInt8](repeating: 0xa5, count: 1 << 20)
        let commands = [
            PaintCommand(kind: .path, payloadOffset: 0, payloadLength: UInt32(payload.count))
        ]
        let handle = try register(commands, payload: payload, at: boundary)
        let content = try #require(
            boundary.host.paintContents.content(PaintContentHandle(raw: handle)))
        #expect(content.commands == commands)
        #expect(content.payload == payload)
        #expect(sharesStorage(content.payload, payload))
        #expect(sharesStorage(content.commands, commands))
    }

    /// A frame can draw content its view has already replaced, so what the
    /// commands name lives until the last holder of the content is gone.
    @Test func aDrawingKeepsItsResourcesWhileAnythingMayDrawIt() throws {
        final class Layout: Sendable {}
        let boundary = makeBoundary()
        weak var layout: Layout?
        let handle: PaintContentHandle
        do {
            let made = Layout()
            layout = made
            handle = PaintContentHandle(
                raw: try register(
                    [PaintCommand(kind: .textLayout, textLayoutHandle: 1)], payload: [],
                    resources: [made], at: boundary))
        }
        var drawn = boundary.host.paintContents.content(handle)
        #expect(drawn != nil)
        boundary.host.paintContents.release(handle)
        #expect(boundary.host.paintContents.count == 0)
        #expect(layout != nil)
        drawn = nil
        #expect(layout == nil)
    }

    private func sharesStorage<Element>(_ lhs: [Element], _ rhs: [Element]) -> Bool {
        lhs.withUnsafeBufferPointer { lhs in
            rhs.withUnsafeBufferPointer { rhs in
                unsafe lhs.baseAddress == rhs.baseAddress && lhs.count == rhs.count
            }
        }
    }

    @Test func malformedCommandsRejectWithoutRegisteringContent() {
        let invalidCommands = [
            PaintCommand(
                kind: .rect,
                flags: PaintCommandFlags(rawValue: 1 << 31)),
            PaintCommand(
                kind: .rect,
                flags: [.capRound, .capSquare]),
            PaintCommand(
                kind: .rect,
                flags: [.joinRound, .joinBevel]),
            PaintCommand(
                kind: .path,
                payloadOffset: 2,
                payloadLength: UInt32.max),
        ]

        for command in invalidCommands {
            let boundary = makeBoundary()
            #expect(
                throws: PaintContentRegistrationError.invalidArgument
            ) {
                try register([command], payload: [1, 2, 3], at: boundary)
            }
            #expect(boundary.host.paintContents.count == 0)
        }
    }

    @Test func everyPaintEnumAndFlagAccessorSurvivesRegistration() throws {
        let blends: [PaintBlendMode] = [
            .srcOver, .src, .multiply, .screen,
            .plus, .overlay, .dstIn, .dstOut,
        ]
        let caps: [PaintStrokeCap] = [.butt, .round, .square]
        let joins: [PaintStrokeJoin] = [.miter, .round, .bevel]
        let shadings: [PaintShading] = [
            .color, .linearGradient, .radialGradient,
            .sweepGradient, .effect,
        ]
        var commands: [PaintCommand] = []
        for blend in blends {
            for cap in caps {
                for join in joins {
                    for shading in shadings {
                        commands.append(
                            PaintCommand(
                                kind: .rect,
                                shading: shading,
                                blend: blend,
                                stroke: true,
                                antialias: false,
                                evenOddFill: true,
                                tintsImage: true,
                                strokeCap: cap,
                                strokeJoin: join,
                                transform: PaintTransform(
                                    a: 1, b: 2, c: 3,
                                    d: 4, tx: 5, ty: 6)))
                    }
                }
            }
        }

        let boundary = makeBoundary()
        let handle = try register(commands, payload: [], at: boundary)
        let stored = boundary.host.paintContents.commands(
            PaintContentHandle(raw: handle))
        #expect(stored == commands)
    }
}
