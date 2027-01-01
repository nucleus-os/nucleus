package import FrameExecution
package import BitmeadowRendering
package import RenderModel
import SkiaGraphiteBridge

#if os(Windows)
import ucrt
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif canImport(Darwin)
import Darwin
#endif

extension ImageDecodeQueue {
    package convenience init(wakeSink: any AsyncRenderWakeSink, workerCount: Int = 1) {
        self.init(wakeSink: wakeSink, workerCount: workerCount, decodeOperation: Self.decode)
    }

    package static func probeMetadata(
        _ source: ImageSource
    ) -> Result<ImageMetadata, ImageDecodeFailure> {
        switch source.content {
        case .raw(let buffer):
            guard
                let dimensions = validatedDimensions(
                    width: buffer.width,
                    height: buffer.height,
                    bytesPerPixel: 4)
            else { return .failure(.limitExceeded) }
            guard buffer.isWellFormed else {
                return .failure(.invalidDimensions)
            }
            return .success(
                ImageMetadata(
                    width: dimensions.width,
                    height: dimensions.height,
                    isVector: false))
        case .file(let path):
            switch openEncodedFile(path) {
            case .failure(let failure):
                return .failure(failure)
            case .success(let fileDescriptor):
                defer { closeEncodedFile(fileDescriptor) }
                return mapMetadata(
                    bitmeadow.skia.probeEncodedImageFileDescriptor(
                        fileDescriptor))
            }
        case .encoded(let bytes):
            guard !bytes.isEmpty else {
                return .failure(.unreadableInput)
            }
            guard bytes.count <= Limits.maximumEncodedBytes else {
                return .failure(.limitExceeded)
            }
            return mapMetadata(
                bitmeadow.skia.probeEncodedImageMemory(bytes.span))
        }
    }

    package static func decode(
        _ source: ImageSource
    ) -> Result<DecodedImage, ImageDecodeFailure> {
        switch source.content {
        case .file(let path):
            guard let bounds = validatedTargetBounds(source) else {
                return .failure(targetFailure(source))
            }
            switch openEncodedFile(path) {
            case .failure(let failure):
                return .failure(failure)
            case .success(let fileDescriptor):
                defer { closeEncodedFile(fileDescriptor) }
                return mapDecode(
                    bitmeadow.skia.decodeEncodedImageFileDescriptor(
                        fileDescriptor,
                        bounds.width,
                        bounds.height))
            }
        case .encoded(let bytes):
            guard !bytes.isEmpty else {
                return .failure(.unreadableInput)
            }
            guard bytes.count <= Limits.maximumEncodedBytes else {
                return .failure(.limitExceeded)
            }
            guard let bounds = validatedTargetBounds(source) else {
                return .failure(targetFailure(source))
            }
            return mapDecode(
                bitmeadow.skia.decodeEncodedImageMemory(
                    bytes.span,
                    bounds.width,
                    bounds.height))
        case .raw:
            return decodeRaw(source)
        }
    }

    private static func validatedTargetBounds(
        _ source: ImageSource
    ) -> (width: Int32, height: Int32)? {
        validatedDimensions(
            width: Int(source.maxWidth),
            height: Int(source.maxHeight),
            bytesPerPixel: 4)
    }

    private static func targetFailure(
        _ source: ImageSource
    ) -> ImageDecodeFailure {
        source.maxWidth == 0 || source.maxHeight == 0
            ? .invalidDimensions
            : .limitExceeded
    }

    private static func openEncodedFile(
        _ path: String
    ) -> Result<Int32, ImageDecodeFailure> {
        guard !path.isEmpty else { return .failure(.unreadableInput) }
        #if os(Windows)
        // The UCRT opens a UTF-16 path; its descriptors are what Skia maps.
        var fileDescriptor: Int32 = -1
        let opened = path.withCString(encodedAs: UTF16.self) {
            unsafe _wsopen_s(
                &fileDescriptor, $0, _O_RDONLY | _O_BINARY | _O_NOINHERIT, _SH_DENYWR, 0)
        }
        guard opened == 0, fileDescriptor >= 0 else {
            return .failure(.unreadableInput)
        }
        var metadata = _stat64()
        guard unsafe _fstat64(fileDescriptor, &metadata) == 0,
            metadata.st_size > 0
        else {
            closeEncodedFile(fileDescriptor)
            return .failure(.unreadableInput)
        }
        #else
        let fileDescriptor = unsafe open(path, O_RDONLY | O_CLOEXEC)
        guard fileDescriptor >= 0 else {
            return .failure(.unreadableInput)
        }
        var metadata = stat()
        guard unsafe fstat(fileDescriptor, &metadata) == 0,
            metadata.st_size > 0
        else {
            closeEncodedFile(fileDescriptor)
            return .failure(.unreadableInput)
        }
        #endif
        guard UInt64(metadata.st_size) <= UInt64(Limits.maximumEncodedBytes)
        else {
            closeEncodedFile(fileDescriptor)
            return .failure(.limitExceeded)
        }
        return .success(fileDescriptor)
    }

    private static func closeEncodedFile(_ fileDescriptor: Int32) {
        #if os(Windows)
        _ = _close(fileDescriptor)
        #else
        _ = close(fileDescriptor)
        #endif
    }

    private static func mapMetadata(
        _ metadata: bitmeadow.skia.EncodedImageMetadata
    ) -> Result<ImageMetadata, ImageDecodeFailure> {
        guard metadata.isSuccess() else {
            return .failure(mapFailure(metadata.status))
        }
        return .success(
            ImageMetadata(
                width: metadata.width,
                height: metadata.height,
                isVector: metadata.isVector))
    }

    private static func mapDecode(
        _ decoded: bitmeadow.skia.RasterDecodeResult
    ) -> Result<DecodedImage, ImageDecodeFailure> {
        guard decoded.isSuccess() else {
            return .failure(mapFailure(decoded.status))
        }
        return .success(DecodedImage(image: decoded.image))
    }

    private static func mapFailure(
        _ status: bitmeadow.skia.RasterDecodeStatus
    ) -> ImageDecodeFailure {
        switch status {
        case .unreadableInput:
            .unreadableInput
        case .unsupportedFormat:
            .unsupportedFormat
        case .invalidDimensions:
            .invalidDimensions
        case .limitExceeded:
            .limitExceeded
        case .decodeFailure, .success:
            .decodeFailure
        @unknown default:
            .decodeFailure
        }
    }
}
