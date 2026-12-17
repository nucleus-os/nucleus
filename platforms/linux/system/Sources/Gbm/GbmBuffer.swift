import Glibc
package import Drm
internal import GbmC

/// One GBM device per render connection. GBM borrows the DRM descriptor.
@safe package final class GbmDevice {
    private let node: DrmDeviceLifetime
    fileprivate let handle: OpaquePointer

    package init?(_ node: DrmDeviceLifetime) {
        guard let device = unsafe gbm_create_device(node.fileDescriptor) else { return nil }
        self.node = node
        unsafe handle = device
    }

    deinit { unsafe gbm_device_destroy(handle) }
}

/// One scanout allocation. Each memory plane must alias the same object,
/// so a single descriptor covers both Vulkan import and reservation fences.
@safe package final class GbmBuffer {
    private let device: GbmDevice
    private let handle: OpaquePointer
    package let fileDescriptor: Int32
    package let modifier: UInt64
    package let planes: [(offset: UInt32, stride: UInt32)]

    package init?(
        device: GbmDevice, width: UInt32, height: UInt32, format: UInt32, modifiers: [UInt64]
    ) {
        guard width > 0, height > 0, !modifiers.isEmpty,
            let count = UInt32(exactly: modifiers.count)
        else { return nil }
        let flags = GBM_BO_USE_RENDERING.rawValue | GBM_BO_USE_SCANOUT.rawValue
        // GBM reads the modifier list only during creation.
        guard
            let bo = modifiers.withUnsafeBufferPointer({ values in
                unsafe gbm_bo_create_with_modifiers2(
                    device.handle, width, height, format, values.baseAddress, count, flags)
            })
        else { return nil }
        var adopted = false
        defer { if !adopted { unsafe gbm_bo_destroy(bo) } }
        let layout = unsafe gbm_bo_get_modifier(bo)
        let n = unsafe gbm_bo_get_plane_count(bo)
        guard unsafe gbm_bo_get_format(bo) == format,
            unsafe gbm_bo_get_width(bo) == width,
            unsafe gbm_bo_get_height(bo) == height,
            layout != 0x00ff_ffff_ffff_ffff, modifiers.contains(layout), (1...3).contains(n)
        else { return nil }
        let object = unsafe gbm_bo_get_handle(bo).u32
        var planes: [(offset: UInt32, stride: UInt32)] = []
        for i in 0..<n {
            let stride = unsafe gbm_bo_get_stride_for_plane(bo, i)
            let offset = unsafe gbm_bo_get_offset(bo, i)
            guard stride > 0, unsafe gbm_bo_get_handle_for_plane(bo, i).u32 == object,
                !planes.contains(where: { $0.offset == offset })
            else { return nil }
            planes.append((offset, stride))
        }
        let fd = unsafe gbm_bo_get_fd(bo)
        guard fd >= 0 else { return nil }
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else {
            close(fd)
            return nil
        }
        self.device = device
        unsafe handle = bo
        self.planes = planes
        modifier = layout
        fileDescriptor = fd
        adopted = true
    }

    deinit {
        close(fileDescriptor)
        unsafe gbm_bo_destroy(handle)
    }
}
