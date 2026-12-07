import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import NIOWebSocket
import NucleusReactRuntimeCxxBridge
import Synchronization

/// What a `ReactWebSocket` reports, on its event loop.
package struct ReactWebSocketEvents: Sendable {
    /// The connection opened, or failed with the message.
    package var didConnect: @Sendable (_ connected: Bool, _ error: String) -> Void
    package var didReceiveText: @Sendable (String) -> Void
    package var didReceiveBinary: @Sendable ([UInt8]) -> Void
    /// The connection closed, once, with the reason.
    package var didClose: @Sendable (String) -> Void

    package init(
        didConnect: @escaping @Sendable (_ connected: Bool, _ error: String) -> Void,
        didReceiveText: @escaping @Sendable (String) -> Void,
        didReceiveBinary: @escaping @Sendable ([UInt8]) -> Void = { _ in },
        didClose: @escaping @Sendable (String) -> Void
    ) {
        self.didConnect = didConnect
        self.didReceiveText = didReceiveText
        self.didReceiveBinary = didReceiveBinary
        self.didClose = didClose
    }
}

/// React Native's networking module's C++ callbacks, which the runtime calls
/// from any thread.
private struct NetworkWebSocketCallbacks: @unchecked Sendable {
    let value: nucleus.react.NetworkWebSocketCallbacks
}

extension ReactNetworkTransport {
    func createWebSocket(
        callbacks: nucleus.react.NetworkWebSocketCallbacks
    ) -> nucleus.react.NetworkWebSocket {
        let callbacks = NetworkWebSocketCallbacks(value: callbacks)
        let socket = ReactWebSocket(
            events: ReactWebSocketEvents(
                didConnect: { connected, error in
                    callbacks.value.didConnect(connected, std.string(error))
                },
                didReceiveText: { text in
                    callbacks.value.didReceiveText(std.string(text))
                },
                didReceiveBinary: { bytes in
                    var cxxBytes = nucleus.react.NetworkBytes()
                    cxxBytes.reserve(bytes.count)
                    for byte in bytes { cxxBytes.push_back(byte) }
                    callbacks.value.didReceiveBinary(cxxBytes)
                },
                didClose: { reason in
                    callbacks.value.didClose(std.string(reason))
                }))
        return unsafe nucleus.react.NetworkWebSocket(
            .init { [socket] url in socket.connect(url: String(url)) },
            .init { [socket] text in socket.send(text: String(text)) },
            .init { [socket] bytes in socket.send(bytes: Array(bytes)) },
            .init { [socket] in socket.ping() },
            .init { [socket] reason in socket.close(reason: String(reason)) }
        )
    }
}

/// A WebSocket client on SwiftNIO: React Native's `WebSocket` module and the
/// development server connection both use it.
@safe package final class ReactWebSocket: @unchecked Sendable {
    private static let maximumMessageBytes = 16 * 1024 * 1024

    private struct State {
        var channel: Channel?
        var closeRequested = false
        var closeReported = false
        var fragmentedText: ByteBuffer?
        var fragmentedBinary: ByteBuffer?
    }

    private let eventLoopGroup: MultiThreadedEventLoopGroup
    private let events: ReactWebSocketEvents
    private let state = Mutex(State())

    package init(
        events: ReactWebSocketEvents,
        eventLoopGroup: MultiThreadedEventLoopGroup = .singleton
    ) {
        self.eventLoopGroup = eventLoopGroup
        self.events = events
    }

    deinit {
        close(reason: "runtime shutdown")
    }

    /// A frame this client sends. A client masks every frame with a fresh
    /// key (RFC 6455 §5.3), and servers close the connection on one that is
    /// not masked.
    private static func clientFrame(opcode: WebSocketOpcode, data: ByteBuffer) -> WebSocketFrame {
        WebSocketFrame(fin: true, opcode: opcode, maskKey: .random(), data: data)
    }

    /// Opens the socket `value` names. `http` and `https` name the same
    /// endpoints as `ws` and `wss`, as React Native's other platforms accept
    /// them: Metro's HMR client opens its `/hot` socket from the server's
    /// `http` origin.
    package func connect(url value: String) {
        guard
            let url = URL(string: value),
            let scheme = url.scheme?.lowercased(),
            ["ws", "wss", "http", "https"].contains(scheme),
            let host = url.host
        else {
            reportConnection(false, error: "invalid WebSocket URL")
            return
        }

        let secure = scheme == "wss" || scheme == "https"
        let port = url.port ?? (secure ? 443 : 80)
        let path = url.path.isEmpty ? "/" : url.path
        let uri = url.query.map { "\(path)?\($0)" } ?? path
        let inbound = ReactWebSocketInboundHandler(socket: self)
        let requestHandler = WebSocketUpgradeRequestHandler(
            host: host,
            port: port,
            secure: secure,
            uri: uri,
            failure: { [weak self] error in
                self?.reportConnection(false, error: error)
            }
        )
        let upgrader = NIOWebSocketClientUpgrader(
            upgradePipelineHandler: { [socket = self] channel, _ in
                channel.pipeline.addHandler(inbound).map {
                    socket.didUpgrade(channel)
                }
            }
        )
        let upgradeConfiguration: NIOHTTPClientUpgradeSendableConfiguration = (
            upgraders: [upgrader],
            completionHandler: { context in
                context.pipeline.removeHandler(requestHandler, promise: nil)
            }
        )

        let bootstrap = ClientBootstrap(group: eventLoopGroup)
            .channelInitializer { channel in
                if secure {
                    do {
                        let configuration = TLSConfiguration.makeClientConfiguration()
                        let context = try NIOSSLContext(configuration: configuration)
                        let handler = try NIOSSLClientHandler(
                            context: context,
                            serverHostname: host
                        )
                        try channel.pipeline.syncOperations.addHandler(handler)
                        return channel.pipeline.addHTTPClientHandlers(
                            withClientUpgrade: upgradeConfiguration
                        ).flatMap {
                            channel.pipeline.addHandler(requestHandler)
                        }
                    } catch {
                        return channel.eventLoop.makeFailedFuture(error)
                    }
                }
                return channel.pipeline.addHTTPClientHandlers(
                    withClientUpgrade: upgradeConfiguration
                ).flatMap {
                    channel.pipeline.addHandler(requestHandler)
                }
            }

        bootstrap.connect(host: host, port: port).whenFailure { [weak self] error in
            self?.reportConnection(false, error: String(describing: error))
        }
    }

    package func send(text: String) {
        guard let channel = state.withLock({ $0.channel }) else { return }
        let frame = Self.clientFrame(
            opcode: .text,
            data: channel.allocator.buffer(string: text)
        )
        channel.writeAndFlush(frame, promise: nil)
    }

    package func send(bytes: [UInt8]) {
        guard bytes.count <= Self.maximumMessageBytes,
            let channel = state.withLock({ $0.channel })
        else { return }
        let frame = Self.clientFrame(
            opcode: .binary,
            data: channel.allocator.buffer(bytes: bytes)
        )
        channel.writeAndFlush(frame, promise: nil)
    }

    package func ping() {
        guard let channel = state.withLock({ $0.channel }) else { return }
        let frame = Self.clientFrame(
            opcode: .ping,
            data: channel.allocator.buffer(capacity: 0)
        )
        channel.writeAndFlush(frame, promise: nil)
    }

    package func close(reason: String) {
        let channel = state.withLock { state -> Channel? in
            guard !state.closeRequested else { return nil }
            state.closeRequested = true
            return state.channel
        }
        // React Native erases the client as soon as close returns. Report
        // synchronously while its callback state is still owned.
        didClose(reason: reason)
        guard let channel else { return }
        var data = channel.allocator.buffer(capacity: 2 + reason.utf8.count)
        data.writeInteger(UInt16(1000), endianness: .big)
        data.writeString(reason)
        channel.writeAndFlush(
            Self.clientFrame(opcode: .connectionClose, data: data)
        ).flatMap {
            channel.close()
        }.whenFailure { _ in
            channel.close(promise: nil)
        }
    }

    fileprivate func didReceive(_ frame: WebSocketFrame, context: ChannelHandlerContext) {
        switch frame.opcode {
        case .text:
            if frame.fin {
                deliverText(frame.data, context: context)
            } else {
                let accepted = state.withLock { state -> Bool in
                    guard state.fragmentedText == nil, state.fragmentedBinary == nil,
                        frame.data.readableBytes <= Self.maximumMessageBytes
                    else { return false }
                    state.fragmentedText = frame.data
                    return true
                }
                if !accepted {
                    closeProtocolError(context: context)
                }
            }
        case .continuation:
            let continuation = state.withLock {
                state -> (valid: Bool, text: ByteBuffer?, binary: ByteBuffer?) in
                let isText = state.fragmentedText != nil
                guard var accumulated = state.fragmentedText ?? state.fragmentedBinary else {
                    return (false, nil, nil)
                }
                var fragment = frame.data
                guard
                    accumulated.readableBytes + fragment.readableBytes
                        <= Self.maximumMessageBytes
                else {
                    state.fragmentedText = nil
                    state.fragmentedBinary = nil
                    return (false, nil, nil)
                }
                accumulated.writeBuffer(&fragment)
                if frame.fin {
                    state.fragmentedText = nil
                    state.fragmentedBinary = nil
                    return isText ? (true, accumulated, nil) : (true, nil, accumulated)
                }
                if isText {
                    state.fragmentedText = accumulated
                } else {
                    state.fragmentedBinary = accumulated
                }
                return (true, nil, nil)
            }
            guard continuation.valid else {
                closeProtocolError(context: context)
                return
            }
            if let text = continuation.text { deliverText(text, context: context) }
            if let binary = continuation.binary { deliverBinary(binary, context: context) }
        case .ping:
            context.writeAndFlush(
                NIOAny(Self.clientFrame(opcode: .pong, data: frame.unmaskedData)),
                promise: nil
            )
        case .connectionClose:
            context.close(promise: nil)
        case .binary:
            guard frame.data.readableBytes <= Self.maximumMessageBytes else {
                closeProtocolError(context: context)
                return
            }
            if frame.fin {
                deliverBinary(frame.data, context: context)
            } else {
                let accepted = state.withLock { state -> Bool in
                    guard state.fragmentedText == nil, state.fragmentedBinary == nil else {
                        return false
                    }
                    state.fragmentedBinary = frame.data
                    return true
                }
                if !accepted { closeProtocolError(context: context) }
            }
        case .pong:
            break
        default:
            context.close(promise: nil)
        }
    }

    private func deliverText(_ data: ByteBuffer, context: ChannelHandlerContext) {
        guard data.readableBytes <= Self.maximumMessageBytes else {
            closeProtocolError(context: context)
            return
        }
        var data = data
        let bytes = data.readBytes(length: data.readableBytes) ?? []
        guard let text = String(bytes: bytes, encoding: .utf8) else {
            closeProtocolError(context: context)
            return
        }
        events.didReceiveText(text)
    }

    private func deliverBinary(_ data: ByteBuffer, context: ChannelHandlerContext) {
        guard data.readableBytes <= Self.maximumMessageBytes else {
            closeProtocolError(context: context)
            return
        }
        let bytes =
            data.getBytes(at: data.readerIndex, length: data.readableBytes) ?? []
        events.didReceiveBinary(bytes)
    }

    private func closeProtocolError(context: ChannelHandlerContext) {
        let channel = context.channel
        var data = channel.allocator.buffer(capacity: 2)
        data.writeInteger(UInt16(1002), endianness: .big)
        context.writeAndFlush(
            NIOAny(Self.clientFrame(opcode: .connectionClose, data: data))
        ).flatMap {
            channel.close()
        }.whenFailure { _ in
            channel.close(promise: nil)
        }
    }

    fileprivate func didClose(reason: String) {
        let report = state.withLock { state -> Bool in
            guard !state.closeReported else { return false }
            state.closeReported = true
            state.channel = nil
            return true
        }
        guard report else { return }
        events.didClose(reason)
    }

    private func didUpgrade(_ channel: Channel) {
        let closeImmediately = state.withLock { state -> Bool in
            if state.closeRequested { return true }
            state.channel = channel
            return false
        }
        if closeImmediately {
            channel.close(promise: nil)
        } else {
            reportConnection(true, error: "")
        }
    }

    private func reportConnection(_ connected: Bool, error: String) {
        events.didConnect(connected, error)
    }
}

private final class ReactWebSocketInboundHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = WebSocketFrame

    private weak var socket: ReactWebSocket?

    init(socket: ReactWebSocket) {
        self.socket = socket
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        socket?.didReceive(unwrapInboundIn(data), context: context)
    }

    func channelInactive(context: ChannelHandlerContext) {
        socket?.didClose(reason: "connection closed")
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        socket?.didClose(reason: String(describing: error))
        context.close(promise: nil)
    }
}

private final class WebSocketUpgradeRequestHandler:
    ChannelInboundHandler, RemovableChannelHandler, @unchecked Sendable
{
    typealias InboundIn = HTTPClientResponsePart
    typealias OutboundOut = HTTPClientRequestPart

    private let host: String
    private let port: Int
    private let secure: Bool
    private let uri: String
    private let failure: @Sendable (String) -> Void

    init(
        host: String,
        port: Int,
        secure: Bool,
        uri: String,
        failure: @escaping @Sendable (String) -> Void
    ) {
        self.host = host
        self.port = port
        self.secure = secure
        self.uri = uri
        self.failure = failure
    }

    func channelActive(context: ChannelHandlerContext) {
        var headers = HTTPHeaders()
        let defaultPort = secure ? 443 : 80
        headers.add(name: "Host", value: port == defaultPort ? host : "\(host):\(port)")
        headers.add(name: "Content-Length", value: "0")
        let head = HTTPRequestHead(
            version: .http1_1,
            method: .GET,
            uri: uri,
            headers: headers
        )
        context.write(wrapOutboundOut(.head(head)), promise: nil)
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
        context.fireChannelActive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        if case .head(let head) = unwrapInboundIn(data) {
            failure("WebSocket upgrade rejected with HTTP \(head.status.code)")
            context.close(promise: nil)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        failure(String(describing: error))
        context.close(promise: nil)
    }
}
