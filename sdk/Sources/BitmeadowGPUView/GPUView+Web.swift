#if arch(wasm32)
internal import GPUViewLifecycle
public import BitmeadowGPU
internal import BitmeadowUI
internal import WebImages

/// The device a `GPUView` draws with: the platform's own, so its features stay
/// in reach.
public typealias GPUViewDevice = WebGPUDevice

typealias GPUViewTarget = WebWindowDevice

extension ExternalImageView {
    /// Where this view's window takes frames.
    var gpuViewHost: GPUViewHost<GPUViewTarget> {
        guard let service = webImageService else { return .unavailable }
        // The page has no device while it replaces a lost one.
        guard let device = service.device, window?.surfaceAssociation != nil else {
            return .pending
        }
        guard let size = pixelSize else { return .empty }
        return .ready(device, size)
    }
}
#endif
