import Foundation
import NucleusReactRuntimeCxx
import Synchronization

/// A Chrome DevTools Protocol client on one of Metro's debugger sockets, as
/// React Native DevTools connects. Its socket delivers messages off the main
/// actor and its methods run off it.
final class ReactDevToolsClient: Sendable {
    /// What the socket has delivered.
    private final class Inbox: Sendable {
        let messages = Mutex<[String]>([])
        let closed = Mutex(false)
    }

    private let socket: ReactWebSocket
    private let inbox: Inbox
    private let nextID = Mutex(1)

    private init(socket: ReactWebSocket, inbox: Inbox) {
        self.socket = socket
        self.inbox = inbox
    }

    /// Connects to `url`, a target's `webSocketDebuggerUrl`.
    @concurrent
    static func connect(to url: String) async throws -> ReactDevToolsClient {
        let (opened, continuation) = AsyncStream<Bool>.makeStream()
        let inbox = Inbox()
        let socket = ReactWebSocket(
            events: ReactWebSocketEvents(
                didConnect: { connected, _ in continuation.yield(connected) },
                didReceiveText: { text in inbox.messages.withLock { $0.append(text) } },
                didClose: { _ in
                    inbox.closed.withLock { $0 = true }
                    continuation.finish()
                }))
        let client = ReactDevToolsClient(socket: socket, inbox: inbox)
        socket.connect(url: url)
        var iterator = opened.makeAsyncIterator()
        guard await iterator.next() == true else {
            throw ReactTestFailure("could not connect to the debugger socket \(url)")
        }
        return client
    }

    deinit {
        socket.close(reason: "done")
    }

    /// Calls `method` and returns its result, or throws its error.
    @concurrent
    func call(
        _ method: String, _ parameters: sending [String: Any] = [:],
        timeout: Duration = .seconds(60)
    ) async throws -> sending [String: Any] {
        let id = nextID.withLock { id in
            defer { id += 1 }
            return id
        }
        let request = try JSONSerialization.data(
            withJSONObject: ["id": id, "method": method, "params": parameters])
        socket.send(text: String(decoding: request, as: UTF8.self))
        let response = try await message("the response to \(method)", timeout: timeout) {
            $0["id"] as? Int == id
        }
        if let error = response["error"] {
            throw ReactTestFailure("\(method) failed: \(error)")
        }
        return response["result"] as? [String: Any] ?? [:]
    }

    /// The parameters of the first `method` event, received at any time,
    /// whose parameters satisfy `matches`.
    @concurrent
    func event(
        _ method: String, timeout: Duration = .seconds(60),
        where matches: @Sendable ([String: Any]) -> Bool = { _ in true }
    ) async throws -> sending [String: Any] {
        let event = try await message("a \(method) event", timeout: timeout) { message in
            message["method"] as? String == method
                && matches(message["params"] as? [String: Any] ?? [:])
        }
        return event["params"] as? [String: Any] ?? [:]
    }

    @concurrent
    private func message(
        _ description: String, timeout: Duration,
        where matches: ([String: Any]) -> Bool
    ) async throws -> [String: Any] {
        let deadline = ContinuousClock.now + timeout
        var searched = 0
        while true {
            let messages = inbox.messages.withLock { $0 }
            for text in messages[searched...] {
                if let object = try? JSONSerialization.jsonObject(with: Data(text.utf8))
                    as? [String: Any], matches(object)
                {
                    return object
                }
            }
            searched = messages.count
            guard !inbox.closed.withLock({ $0 }) else {
                throw ReactTestFailure("the debugger socket closed before \(description)")
            }
            guard ContinuousClock.now < deadline else {
                throw ReactTestFailure(
                    "timed out waiting for \(description); received:\n"
                        + messages.suffix(20).joined(separator: "\n"))
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

extension [String: Any] {
    /// The value at a dotted path of nested objects, such as `result.value`.
    subscript(path path: String) -> Any? {
        var value: Any? = self
        for key in path.split(separator: ".") {
            value = (value as? [String: Any])?[String(key)]
        }
        return value
    }
}
