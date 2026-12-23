#if os(Linux) || os(macOS) || os(Windows)
import Foundation
import Testing

@testable import Renderer

@Suite struct DesktopLaunchCheckTests {
    @Test func discardedCopyCannotReplacePresentedPixels() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let launch = DesktopLaunch(directory: directory, capture: true)
        let dropped = DesktopLaunchCheck(launch)
        let shown = DesktopLaunchCheck(launch)
        await dropped.save(width: 1, height: 1, bytes: [1, 2, 3, 255])
        let pixels = directory.appendingPathComponent("bgra")
        #expect(!FileManager.default.fileExists(atPath: pixels.path))
        await shown.save(width: 1, height: 1, bytes: [4, 5, 6, 255])
        shown.resolve()
        dropped.resolve()
        let result = directory.appendingPathComponent("result")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: result.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try Data(contentsOf: pixels) == Data("1 1\n".utf8) + Data([4, 5, 6, 255]))
    }

    @Test(arguments: [true, false])
    func requiresBothSignals(presentationFirst: Bool) async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let result = directory.appendingPathComponent("result")
        let check = DesktopLaunchCheck(DesktopLaunch(directory: directory, capture: true))
        let pixel: [UInt8] = [7, 9, 11, 255]
        if presentationFirst {
            await check.presentation(nil)
        } else {
            await check.save(width: 1, height: 1, bytes: pixel)
        }
        #expect(!FileManager.default.fileExists(atPath: result.path))
        if presentationFirst {
            await check.save(width: 1, height: 1, bytes: pixel)
        } else {
            await check.presentation(nil)
        }
        await check.presentation("detached")
        #expect(try String(contentsOf: result, encoding: .utf8) == "presented")
        let data = try Data(contentsOf: directory.appendingPathComponent("bgra"))
        #expect(data == Data("1 1\n".utf8) + Data(pixel))
    }

    @Test(arguments: [true, false])
    func rejectsMissingEvidence(readbackFailed: Bool) async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let check = DesktopLaunchCheck(DesktopLaunch(directory: directory, capture: true))
        if readbackFailed {
            await check.copy(nil)
        } else {
            await check.presentation("discarded")
        }
        await check.presentation(nil)
        await check.save(width: 1, height: 1, bytes: [0, 0, 0, 255])
        let result = try String(
            contentsOf: directory.appendingPathComponent("result"), encoding: .utf8)
        #expect(result.hasPrefix("error "))
        let pixels = directory.appendingPathComponent("bgra")
        #expect(!FileManager.default.fileExists(atPath: pixels.path))
    }

    private func temporaryDirectory() throws -> URL {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }
}
#endif
