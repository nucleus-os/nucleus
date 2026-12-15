import Foundation
#if os(Linux)
import FoundationNetworking
#endif

// Native fixture assembly. The local preview provides the same read-only
// survey response as the browser. Never send notebook contents or cookies.
struct NotebookProvider: NotebookServices {
    private let disk: NotebookDisk
    private let survey: URL

    init(directory: URL? = nil, survey: URL = URL(string: "http://127.0.0.1:8792/survey.txt")!) {
        self.disk = NotebookDisk(directory: directory)
        self.survey = survey
    }

    func restore() async throws -> String? { try await disk.restore() }
    func save(_ snapshot: String) async throws { try await disk.save(snapshot) }

    func fetchObservation() async throws -> String {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForResource = 15
        let (chunks, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        let session = URLSession(
            configuration: config, delegate: SurveyResponse(continuation), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        session.dataTask(with: survey).resume()
        var data = Data()
        for try await chunk in chunks { data.append(chunk) }
        try Task.checkCancellation()
        guard let text = String(data: data, encoding: .utf8) else {
            throw NotebookError.invalidData
        }
        return text
    }
}

private actor NotebookDisk {
    private let directory: URL?

    init(directory: URL?) { self.directory = directory }

    private func location() throws -> URL {
        if let directory { return directory.appendingPathComponent("observations.txt") }
        let root = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil,
            create: false)
        return root.appendingPathComponent("NucleusFieldNotes/observations.txt")
    }

    func restore() throws -> String? {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: location())
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            return nil
        }
        defer { try? handle.close() }
        var data = Data()
        while data.count <= 65536, let chunk = try handle.read(upToCount: 65537 - data.count),
            !chunk.isEmpty
        {
            data.append(chunk)
        }
        guard data.count <= 65536, let text = String(data: data, encoding: .utf8)
        else { throw NotebookError.invalidData }
        return text
    }

    func save(_ text: String) throws {
        guard text.utf8.count <= 65536 else { throw NotebookError.invalidData }
        let url = try location()
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Task.checkCancellation()
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
        } catch CocoaError.fileWriteOutOfSpace { throw NotebookError.quota }
    }
}

// URLSession delivers these callbacks on its serial delegate queue.
private final class SurveyResponse: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let stream: AsyncThrowingStream<Data, Error>.Continuation
    private var remaining = 65536

    init(_ stream: AsyncThrowingStream<Data, Error>.Continuation) { self.stream = stream }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard data.count <= remaining else {
            stream.finish(throwing: NotebookError.invalidData)
            dataTask.cancel()
            return
        }
        remaining -= data.count
        stream.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?)
    {
        guard error == nil, (task.response as? HTTPURLResponse)?.statusCode == 200 else {
            stream.finish(throwing: NotebookError.unavailable)
            return
        }
        stream.finish()
    }
}
