package import UIKit
import UniformTypeIdentifiers

/// Each picker owns one reply. Discard callbacks from a dismissed controller
/// even when a replacement picker is already up.
@MainActor
package final class SceneDocuments: NSObject, UIDocumentPickerDelegate,
    UIAdaptivePresentationControllerDelegate
{
    weak var window: UIWindow?
    package private(set) var picker: UIDocumentPickerViewController?
    package private(set) var stagedFile: URL?
    private var reply: CheckedContinuation<URL?, Never>?

    package func importDocument() async throws -> Data? {
        let controller = UIDocumentPickerViewController(
            forOpeningContentTypes: [.data], asCopy: false)
        guard let url = try await choose(controller) else { return nil }
        let data = try await Self.read(url)
        try Task.checkCancellation()
        guard window != nil else { throw CancellationError() }
        return data
    }

    @concurrent private static func read(_ url: URL) async throws -> Data {
        try Task.checkCancellation()
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var error: NSError?
        var result: Result<Data, any Error>?
        // The coordinator calls its accessor synchronously while the URL is scoped.
        unsafe NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) {
            local in
            result = Result {
                try Task.checkCancellation()
                let file = try FileHandle(forReadingFrom: local)
                defer { try? file.close() }
                let limit = 32 << 20
                var data = Data()
                while let chunk = try file.read(upToCount: 256 << 10), !chunk.isEmpty {
                    try Task.checkCancellation()
                    guard chunk.count <= limit - data.count else {
                        throw CocoaError(.fileReadTooLarge)
                    }
                    data.append(chunk)
                }
                return data
            }
        }
        if let error { throw error }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    package func exportDocument(_ data: Data, name: String) async throws -> Bool {
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let directory = URL.temporaryDirectory.appending(
            path: UUID().uuidString, directoryHint: .isDirectory)
        let url = directory.appending(component: name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer {
            if stagedFile == url { stagedFile = nil }
            try? FileManager.default.removeItem(at: directory)
        }
        try await Self.stage(data, at: url)
        guard stagedFile == nil else { throw CocoaError(.featureUnsupported) }
        stagedFile = url
        return try await choose(UIDocumentPickerViewController(forExporting: [url], asCopy: true))
            != nil
    }

    @concurrent private static func stage(_ data: Data, at url: URL) async throws {
        try Task.checkCancellation()
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }

    private func choose(_ controller: UIDocumentPickerViewController) async throws -> URL? {
        try Task.checkCancellation()
        guard picker == nil, let root = window?.rootViewController, root.view.window != nil,
            root.presentedViewController == nil
        else { throw CocoaError(.featureUnsupported) }
        picker = controller
        controller.delegate = self
        let id = ObjectIdentifier(controller)
        let value = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                reply = continuation
                root.present(controller, animated: true)
                controller.presentationController?.delegate = self
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let picker, ObjectIdentifier(picker) == id else { return }
                cancel()
            }
        }
        try Task.checkCancellation()
        return value
    }

    package func documentPicker(
        _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) {
        finish(controller, urls.first)
    }
    package func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        finish(controller, nil)
    }
    package func presentationControllerDidDismiss(
        _ presentationController: UIPresentationController
    ) {
        if let picker, picker === presentationController.presentedViewController {
            finish(picker, nil)
        }
    }
    private func finish(_ controller: UIDocumentPickerViewController, _ value: URL?) {
        guard controller === picker else { return }
        picker = nil
        controller.delegate = nil
        let continuation = reply
        reply = nil
        if controller.presentingViewController != nil && !controller.isBeingDismissed {
            controller.dismiss(animated: false) { continuation?.resume(returning: value) }
        } else {
            continuation?.resume(returning: value)
        }
    }
    package func cancel() {
        guard let picker else { return }
        finish(picker, nil)
    }
}
