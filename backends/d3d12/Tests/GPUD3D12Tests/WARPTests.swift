import D3D12Scenes
import GPUD3D12
import Testing
import WinSDK

// DIAGNOSTIC: report the debug layer's exception 0x87D and continue past it.
nonisolated(unsafe) let diagnosticHandler: UnsafeMutableRawPointer? =
    unsafe AddVectoredExceptionHandler(1) { info in
        guard let record = unsafe info?.pointee.ExceptionRecord?.pointee else { return 0 }
        let code = unsafe record.ExceptionCode
        guard code == 0x87D else { return 0 }
        let count = Int(unsafe record.NumberParameters)
        let words = unsafe record.ExceptionInformation
        var text = "DIAG exception 0x87D parameters \(count):"
        unsafe withUnsafeBytes(of: words) { bytes in
            for index in 0..<min(count, 15) {
                let word = unsafe bytes.load(fromByteOffset: index * 8, as: UInt.self)
                text += " " + String(word, radix: 16)
            }
        }
        print(text)
        return -1
    }

/// GPUD3D12 on WARP, the software rasterizer every Windows installation
/// carries, so the checks run where no GPU is. Every device a process opens
/// on one adapter is the same Direct3D 12 device, so the removal check would
/// remove the others' devices: the checks run one at a time, and each
/// releases its device before the next opens one.
@Suite(.serialized) struct WARPTests {
    init() { _ = unsafe diagnosticHandler }

    /// A back-culling pipeline draws the counter-clockwise triangle with
    /// counter-clockwise faces in front and culls it with clockwise ones,
    /// and each pixel matches the geometry.
    @Test func trianglePixelsMatchTheirGeometry() throws {
        let outcome = try TriangleScene.run(adapter: .software)
        #expect(outcome.front.isEmpty, "front: \(outcome.front.prefix(8))")
        #expect(outcome.back.isEmpty, "back: \(outcome.back.prefix(8))")
    }

    @Test func invalidShadersFailPipelineCreation() throws {
        #expect(try FailureChecks.invalidShaders(.software) == [])
    }

    @Test func unsupportedConfigurationsFailBeforeTheGPU() throws {
        #expect(try FailureChecks.failedInitialization(.software) == [])
    }

    @Test func resourcesDroppedUnderLoadAreReleased() throws {
        #expect(try FailureChecks.cleanupUnderLoad(.software) == [])
    }

    @Test func aRemovedDeviceReportsAndStopsWithoutBlocking() throws {
        #expect(try FailureChecks.removal(.software) == [])
    }

    // Presentation to a window, with the debug layer checking every call.

    @Test func presentedImagesMatchTheirGeometry() throws {
        #expect(try PresentationChecks.present(.software, validation: true) == [])
    }

    @Test func theSurfaceFollowsTheWindowsSize() throws {
        #expect(try PresentationChecks.resize(.software, validation: true) == [])
    }

    @Test func hiddenWindowsTakeNoImages() throws {
        #expect(try PresentationChecks.hidden(.software, validation: true) == [])
    }

    @Test func framesPaceOnTheLatencyObject() throws {
        #expect(try PresentationChecks.pacing(.software, validation: true) == [])
    }

    @Test func replacedAndReleasedSurfacesLetGo() throws {
        #expect(try PresentationChecks.teardown(.software, validation: true) == [])
    }

    @Test func aRemovedDeviceLosesItsSurface() throws {
        #expect(try PresentationChecks.loss(.software, validation: true) == [])
    }
}
