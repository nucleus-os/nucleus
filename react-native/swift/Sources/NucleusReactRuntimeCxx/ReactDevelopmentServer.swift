import AsyncHTTPClient
import Foundation
import NIOCore
import NIOHTTP1

/// A Metro development server, as `nucleus-react start` runs it: the bundle
/// an application loads in development, and the sockets that keep it current.
package struct ReactDevelopmentServer: Sendable, Equatable {
    /// `scheme://host:port`.
    package let origin: URL
    /// The entry point's path without its extension: `index` for `index.tsx`.
    package let entryPoint: String

    package init(origin: URL, entryPoint: String) {
        self.origin = origin
        self.entryPoint = entryPoint
    }

    package var scheme: String { origin.scheme ?? "http" }
    package var host: String { origin.host ?? "localhost" }
    package var port: Int { origin.port ?? (scheme == "https" ? 443 : 80) }

    /// The development bundle for platform `nucleus`, its source excluded
    /// from the source map and its sources named by server URL, so the map
    /// symbolicates through the server.
    package var bundleURL: URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        components.path = "/\(entryPoint).bundle"
        components.queryItems = [
            URLQueryItem(name: "platform", value: "nucleus"),
            URLQueryItem(name: "dev", value: "true"),
            URLQueryItem(name: "lazy", value: "true"),
            URLQueryItem(name: "minify", value: "false"),
            URLQueryItem(name: "inlineSourceMap", value: "false"),
            URLQueryItem(name: "modulesOnly", value: "false"),
            URLQueryItem(name: "runModule", value: "true"),
            URLQueryItem(name: "excludeSource", value: "true"),
            URLQueryItem(name: "sourcePaths", value: "url-server"),
        ]
        return components.url!
    }

    /// The `/message` socket the server broadcasts `reload` on.
    package var messageURL: URL {
        var components = URLComponents()
        components.scheme = scheme == "https" ? "wss" : "ws"
        components.host = host
        components.port = port
        components.path = "/message"
        components.queryItems = [URLQueryItem(name: "role", value: "nucleus")]
        return components.url!
    }

    /// Metro's inspector socket for the device `deviceID`, through which
    /// React Native DevTools reaches the device's pages. `deviceID` is the
    /// device's logical identifier, which `/open-debugger` names it by.
    package func inspectorDeviceURL(
        deviceID: String, deviceName: String, appIdentifier: String
    ) -> URL {
        var components = URLComponents()
        components.scheme = scheme == "https" ? "wss" : "ws"
        components.host = host
        components.port = port
        components.path = "/inspector/device"
        components.queryItems = [
            URLQueryItem(name: "name", value: deviceName),
            URLQueryItem(name: "app", value: appIdentifier),
            URLQueryItem(name: "device", value: deviceID),
            URLQueryItem(name: "profiling", value: "false"),
        ]
        return components.url!
    }

    /// Asks the server to open React Native DevTools on the device
    /// `deviceID`'s most recently registered page.
    package func openDebugger(deviceID: String, using client: HTTPClient = .shared) async throws {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        components.path = "/open-debugger"
        components.queryItems = [URLQueryItem(name: "device", value: deviceID)]
        var request = HTTPClientRequest(url: components.url!.absoluteString)
        request.method = .POST
        let response = try await client.execute(request, timeout: .seconds(30))
        var body = try await response.body.collect(upTo: 1024 * 1024)
        guard response.status == .ok else {
            throw ReactOpenDebuggerError(
                status: Int(response.status.code),
                response: body.readString(length: body.readableBytes) ?? "")
        }
    }

    /// The arguments of `HMRClient.setup`: platform, bundle entry, host, port,
    /// whether Fast Refresh is on, and the scheme.
    package func hotModuleReplacementSetupArguments(fastRefresh: Bool) -> String {
        let arguments: [Any] = [
            "nucleus", "\(entryPoint).bundle", host, port, fastRefresh, scheme,
        ]
        let data = try! JSONSerialization.data(withJSONObject: arguments)
        return String(decoding: data, as: UTF8.self)
    }

    /// Fetches the development bundle. Metro streams its build progress as
    /// multipart parts before the bundle; `progress` receives each one. A
    /// build that fails throws Metro's error.
    package func fetchBundle(
        using client: HTTPClient = .shared,
        progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void
    ) async throws -> String {
        var request = HTTPClientRequest(url: bundleURL.absoluteString)
        request.headers.add(name: "Accept", value: "multipart/mixed")
        let response = try await client.execute(request, timeout: .minutes(10))
        let contentType = response.headers.first(name: "Content-Type") ?? ""
        guard let boundary = MetroMultipartReader.boundary(contentType: contentType) else {
            var body = try await response.body.collect(upTo: 256 * 1024 * 1024)
            let bytes = body.readBytes(length: body.readableBytes) ?? []
            guard response.status == .ok else {
                throw ReactBundleLoadError(metroResponse: bytes, status: Int(response.status.code))
            }
            return String(decoding: bytes, as: UTF8.self)
        }

        var reader = MetroMultipartReader(boundary: boundary)
        var bundle: String?
        for try await chunk in response.body {
            for part in reader.consume(Array(chunk.readableBytesView)) {
                if let status = part.headers["x-http-status"].flatMap(Int.init), status != 200 {
                    throw ReactBundleLoadError(metroResponse: part.body, status: status)
                }
                let partType = part.headers["content-type"] ?? ""
                if partType.hasPrefix("application/json"),
                    let update = try? JSONSerialization.jsonObject(with: Data(part.body))
                        as? [String: Any],
                    let done = update["done"] as? Int,
                    let total = update["total"] as? Int
                {
                    progress(done, total)
                } else if partType.hasPrefix("application/javascript") {
                    bundle = String(decoding: part.body, as: UTF8.self)
                }
            }
        }
        guard let bundle else {
            throw ReactBundleLoadError(
                message: "\(bundleURL.absoluteString) returned no bundle", file: nil)
        }
        return bundle
    }
}

extension ReactDevelopmentServer {
    /// Maps `stack`, whose frames name places in the development bundle, to
    /// the application's sources through the server's source map. Frames the
    /// server marks as React Native's own internals are left out, as LogBox
    /// collapses them.
    package func symbolicate(
        _ stack: [ReactJavaScriptStackFrame],
        using client: HTTPClient = .shared
    ) async throws -> [ReactJavaScriptStackFrame] {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        components.path = "/symbolicate"
        var request = HTTPClientRequest(url: components.url!.absoluteString)
        request.method = .POST
        request.headers.add(name: "Content-Type", value: "application/json")
        let frames: [[String: Any]] = stack.map { frame in
            var entry: [String: Any] = ["file": frame.file, "methodName": frame.methodName]
            entry["lineNumber"] = frame.lineNumber ?? NSNull()
            entry["column"] = frame.column ?? NSNull()
            return entry
        }
        request.body = .bytes(
            ByteBuffer(bytes: try JSONSerialization.data(withJSONObject: ["stack": frames])))
        let response = try await client.execute(request, timeout: .seconds(30))
        var body = try await response.body.collect(upTo: 16 * 1024 * 1024)
        let bytes = body.readBytes(length: body.readableBytes) ?? []
        guard response.status == .ok,
            let object = try JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any],
            let symbolicated = object["stack"] as? [[String: Any]]
        else {
            throw ReactSymbolicationError(
                status: Int(response.status.code),
                response: String(decoding: bytes, as: UTF8.self))
        }
        return symbolicated.compactMap { frame in
            guard frame["collapse"] as? Bool != true else { return nil }
            return ReactJavaScriptStackFrame(
                file: frame["file"] as? String ?? "",
                methodName: frame["methodName"] as? String ?? "",
                lineNumber: frame["lineNumber"] as? Int,
                column: frame["column"] as? Int)
        }
    }
}

/// The development server could not open React Native DevTools.
package struct ReactOpenDebuggerError: Error, Sendable, CustomStringConvertible {
    package let status: Int
    package let response: String

    package var description: String {
        "the development server could not open React Native DevTools (\(status)): \(response)"
    }
}

/// A stack the development server could not symbolicate.
package struct ReactSymbolicationError: Error, Sendable, CustomStringConvertible {
    package let status: Int
    package let response: String

    package var description: String {
        "the development server could not symbolicate the stack (\(status)): \(response)"
    }
}

/// A development bundle the server could not build or serve.
package struct ReactBundleLoadError: Error, Sendable, Equatable, CustomStringConvertible {
    /// Metro's message, without terminal escapes.
    package let message: String
    /// The source file the error is in, when Metro names one.
    package let file: String?

    package init(message: String, file: String?) {
        self.message = message
        self.file = file
    }

    /// Reads Metro's JSON error (`type`, `message`, and for a transform error
    /// `filename` or `errors[].filename`); any other body is the message.
    init(metroResponse body: [UInt8], status: Int) {
        guard
            let object = try? JSONSerialization.jsonObject(with: Data(body)) as? [String: Any]
        else {
            let text = String(decoding: body, as: UTF8.self)
            self.init(
                message: text.isEmpty ? "the development server returned \(status)" : text,
                file: nil)
            return
        }
        let errors = object["errors"] as? [[String: Any]] ?? []
        let file =
            object["filename"] as? String
            ?? errors.lazy.compactMap { $0["filename"] as? String }.first
        let message =
            object["message"] as? String
            ?? errors.lazy.compactMap { $0["description"] as? String }.first
            ?? "the development server returned \(status)"
        self.init(message: Self.strippingTerminalEscapes(message), file: file)
    }

    package var description: String {
        file.map { "\($0): \(message)" } ?? message
    }

    private static func strippingTerminalEscapes(_ text: String) -> String {
        text.replacingOccurrences(
            of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
    }
}

/// Splits Metro's `multipart/mixed` bundle response into its parts as bytes
/// arrive: progress updates first, then the bundle or an error.
package struct MetroMultipartReader {
    package struct Part {
        /// Header names lowercased.
        package var headers: [String: String]
        package var body: [UInt8]
    }

    private let delimiter: [UInt8]
    private var buffer: [UInt8] = []
    private var searchStart = 0
    private var sawFirstDelimiter = false

    package init(boundary: String) {
        delimiter = Array("\r\n--\(boundary)".utf8)
        // The first delimiter may open the body without a preceding CRLF.
        buffer = Array("\r\n".utf8)
    }

    package static func boundary(contentType: String) -> String? {
        guard contentType.lowercased().hasPrefix("multipart/mixed") else { return nil }
        for parameter in contentType.split(separator: ";").dropFirst() {
            let pair = parameter.split(separator: "=", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            if pair.count == 2, pair[0].lowercased() == "boundary" {
                return pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        }
        return nil
    }

    /// The parts `bytes` completes.
    package mutating func consume(_ bytes: [UInt8]) -> [Part] {
        buffer.append(contentsOf: bytes)
        var parts: [Part] = []
        while let match = find(delimiter, from: searchStart) {
            if sawFirstDelimiter, let part = Self.parse(Array(buffer[..<match])) {
                parts.append(part)
            }
            sawFirstDelimiter = true
            buffer.removeSubrange(..<(match + delimiter.count))
            searchStart = 0
        }
        searchStart = max(0, buffer.count - delimiter.count)
        return parts
    }

    private func find(_ needle: [UInt8], from start: Int) -> Int? {
        guard buffer.count >= needle.count, start <= buffer.count - needle.count else {
            return nil
        }
        var index = start
        while index <= buffer.count - needle.count {
            if buffer[index] == needle[0],
                buffer[index..<(index + needle.count)].elementsEqual(needle)
            {
                return index
            }
            index += 1
        }
        return nil
    }

    /// A part as it follows a delimiter: the rest of the delimiter's line,
    /// headers, a blank line, and the body.
    private static func parse(_ bytes: [UInt8]) -> Part? {
        let separator = Array("\r\n\r\n".utf8)
        guard let headerEnd = firstIndex(of: separator, in: bytes) else { return nil }
        let headerText = String(decoding: bytes[..<headerEnd], as: UTF8.self)
        var headers: [String: String] = [:]
        for line in headerText.split(separator: "\r\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }
        return Part(headers: headers, body: Array(bytes[(headerEnd + separator.count)...]))
    }

    private static func firstIndex(of needle: [UInt8], in bytes: [UInt8]) -> Int? {
        guard bytes.count >= needle.count else { return nil }
        for index in 0...(bytes.count - needle.count)
        where bytes[index..<(index + needle.count)].elementsEqual(needle) {
            return index
        }
        return nil
    }
}

/// The application's connection to the server's `/message` socket. It
/// reports `reload` and `devMenu` broadcasts and reconnects for as long as it
/// is running; the first connection after a lost one is reported as a
/// reconnection, since the server may have restarted with a different build.
@MainActor
package final class ReactPackagerConnection {
    package enum Event: Sendable, Equatable {
        case reload
        /// The server's terminal asked for the developer menu.
        case devMenu
        case reconnected
    }

    private let url: URL
    private let handler: @MainActor (Event) -> Void
    private var socket: ReactWebSocket?
    private var reconnectTask: Task<Void, Never>?
    private var hasConnected = false
    private var lostConnection = false
    private var isStopped = false

    package init(url: URL, handler: @escaping @MainActor (Event) -> Void) {
        self.url = url
        self.handler = handler
    }

    isolated deinit {
        stop()
    }

    package func start() {
        guard socket == nil, !isStopped else { return }
        let socket = ReactWebSocket(
            events: ReactWebSocketEvents(
                didConnect: { [weak self] connected, _ in
                    Task { @MainActor in self?.didConnect(connected) }
                },
                didReceiveText: { [weak self] text in
                    Task { @MainActor in self?.didReceive(text) }
                },
                didClose: { [weak self] _ in
                    Task { @MainActor in self?.didDisconnect() }
                }))
        self.socket = socket
        socket.connect(url: url.absoluteString)
    }

    package func stop() {
        isStopped = true
        reconnectTask?.cancel()
        reconnectTask = nil
        socket?.close(reason: "stopped")
        socket = nil
    }

    private func didConnect(_ connected: Bool) {
        guard !isStopped else { return }
        guard connected else {
            didDisconnect()
            return
        }
        if hasConnected, lostConnection {
            lostConnection = false
            handler(.reconnected)
        }
        hasConnected = true
    }

    private func didReceive(_ text: String) {
        guard
            let message = try? JSONSerialization.jsonObject(with: Data(text.utf8))
                as? [String: Any],
            message["version"] as? Int == 2
        else { return }
        switch message["method"] as? String {
        case "reload": handler(.reload)
        case "devMenu": handler(.devMenu)
        default: break
        }
    }

    private func didDisconnect() {
        guard !isStopped, reconnectTask == nil else { return }
        socket = nil
        if hasConnected {
            lostConnection = true
        }
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled else { return }
            self.reconnectTask = nil
            self.start()
        }
    }
}
