#if os(Linux) || os(macOS) || os(Windows)
import Foundation
import Synchronization

/// Initial configuration can replace several submissions before the first
/// presentation. Only the first confirmed submission publishes its rows.
final class DesktopLaunch: Sendable {
    let directory: URL
    let capture: Bool
    let claimed = Atomic(false)

    init(directory: URL, capture: Bool) {
        self.directory = directory
        self.capture = capture
    }

    static func requested() -> DesktopLaunch? {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["BITMEADOW_LAUNCH_DIRECTORY"], !path.isEmpty else {
            return nil
        }
        return DesktopLaunch(
            directory: URL(fileURLWithPath: path, isDirectory: true),
            capture: environment["BITMEADOW_LAUNCH_CAPTURE"] == "1")
    }
}

/// A receipt belongs to one submission. Discarding a receipt also drops
/// its copy, regardless of the order of readback and presentation.
package actor DesktopLaunchCheck {
    private let launch: DesktopLaunch
    private var presented = false
    private var pending: Data?
    private var copyFailed = false
    private var finished = false

    init(_ launch: DesktopLaunch) { self.launch = launch }

    /// Resolve this submission from the display's feedback, never GPU retirement.
    package nonisolated func resolve(_ failure: String? = nil) {
        guard !launch.claimed.exchange(true, ordering: .relaxed) else { return }
        Task { await presentation(failure) }
    }

    func presentation(_ failure: String?) {
        guard !finished, !presented else { return }
        if let failure {
            finish(failure)
            return
        }
        presented = true
        if !launch.capture { finish(nil) } else { publishCopy() }
    }

    func copy(_ pixels: FrameCopyPixels?) {
        guard !finished, pending == nil, launch.capture else { return }
        guard let pixels, let bytes = pixels.bytes() else {
            copyFailed = true
            publishCopy()
            return
        }
        save(width: pixels.width, height: pixels.height, bytes: bytes)
    }

    func save(width: Int, height: Int, bytes: [UInt8]) {
        guard !finished, pending == nil, launch.capture else { return }
        let header = "\(width) \(height)\n"
        pending = Data(header.utf8) + Data(bytes)
        publishCopy()
    }

    private func publishCopy() {
        guard presented, !finished else { return }
        if copyFailed {
            finish("The first frame could not be read back.")
            return
        }
        guard let pending else { return }
        do {
            try pending.write(to: launch.directory.appendingPathComponent("bgra"))
            finish(nil)
        } catch {
            finish("Cannot save the first frame: \(error)")
        }
    }

    private func finish(_ failure: String?) {
        finished = true
        let message = failure.map { "error \($0)" } ?? "presented"
        do {
            try Data(message.utf8).write(
                to: launch.directory.appendingPathComponent("result"), options: .atomic)
        } catch {
            FileHandle.standardError.write(Data("Cannot report presentation: \(error)\n".utf8))
        }
    }
}

extension RenderCore {
    /// Whether a dropped drawable still needs a replacement.
    package var needsLaunchCheck: Bool {
        launchCheck?.claimed.load(ordering: .relaxed) == false
    }

    /// Bind the launch check to a single output on the render owner. Hosts
    /// retain the returned receipt until the matching display outcome.
    package func beginLaunchCheck(outputID: UInt64) -> DesktopLaunchCheck? {
        guard let launch = launchCheck, !launch.claimed.load(ordering: .relaxed),
            let size = admission.target(outputID: outputID)?.pixelSize
        else {
            return nil
        }
        let check = DesktopLaunchCheck(launch)
        if launch.capture {
            launchCopyID &-= 1
            guard let width = Int32(exactly: size.width), let height = Int32(exactly: size.height),
                width > 0, height > 0, Int64(width) * Int64(height) <= 33_554_432,
                requestFrameCopy(
                    launchCopyID,
                    .init(outputID: outputID, width: width, height: height, destination: .pixels),
                    completion: { outcome in
                        let pixels: FrameCopyPixels?
                        if case .copied(let rows) = outcome {
                            pixels = rows
                        } else {
                            pixels = nil
                        }
                        Task { await check.copy(pixels) }
                    })
            else {
                check.resolve("Cannot request a first-frame copy for this surface.")
                return nil
            }
        }
        return check
    }
}
#endif
