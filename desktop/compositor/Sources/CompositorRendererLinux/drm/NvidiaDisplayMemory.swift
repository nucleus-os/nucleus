import CompositorDrmC
import Drm
import Glibc
import Synchronization
import Tracy

/// Tells whether an NVIDIA display device can read a buffer another process
/// allocated.
///
/// Its display hardware reads a framebuffer from one physical block of video
/// memory. nvidia-drm makes a framebuffer of scattered memory all the same,
/// and the display then shows whatever lies behind the first block. The
/// driver has no request that names the placement to an unprivileged process,
/// but its resource manager maps only unscattered video memory through a
/// context DMA, and refuses the rest. The mapping of video memory into one is
/// an address and nothing else, so asking changes nothing.
///
/// Memory never moves once allocated: one answer holds for the buffer's life.
///
/// The requests are the driver's own rather than a published interface, so
/// each instance first puts the question for a block and for scattered memory
/// of its own. A driver that answers either wrongly, or not at all, gives none.
@safe final class NvidiaDisplayMemory: Sendable {
    private let display: DrmDeviceLifetime
    /// The resource manager's file. Closing it frees every object made on it.
    private let control: Int32
    /// The card's file, which gives `control` access to the card.
    private let card: Int32
    private let client: UInt32
    private let device: UInt32
    private let contextDMA: UInt32
    /// The names given to imported objects, apart from those the driver
    /// chooses.
    private let nextImport = Atomic<UInt32>(0x4e55_0000)

    private static let pageSize: UInt64 = 4096
    private static let probeSize: UInt64 = 1 << 20

    init?(display: DrmDeviceLifetime) {
        var info = bitmeadow_nvidia_drm_device_info()
        guard unsafe bitmeadow_nvidia_drm_get_device_info(display.fileDescriptor, &info) == 0,
            let minor = Self.cardMinor(of: display)
        else { return nil }
        let control = unsafe open("/dev/nvidiactl", O_RDWR | O_CLOEXEC)
        guard control >= 0 else { return nil }
        let card = unsafe open("/dev/nvidia\(minor)", O_RDWR | O_CLOEXEC)
        guard card >= 0 else {
            close(control)
            return nil
        }
        var opened = false
        defer {
            if !opened {
                close(card)
                close(control)
            }
        }
        guard bitmeadow_nvidia_register(card, control) == 0,
            let client = unsafe Self.allocate(
                BITMEADOW_NVIDIA_CLASS_CLIENT, in: 0, client: 0, on: control, nil, size: 0)
        else { return nil }

        var identity = bitmeadow_nvidia_gpu_id_info()
        identity.gpu = info.gpu
        guard
            Self.request(
                BITMEADOW_NVIDIA_CONTROL_GPU_ID_INFO, of: client, client: client, on: control,
                &identity)
        else { return nil }
        var parameters = bitmeadow_nvidia_device_parameters()
        parameters.device_instance = identity.device_instance
        guard
            let device = Self.allocate(
                BITMEADOW_NVIDIA_CLASS_DEVICE, in: client, client: client, on: control, &parameters),
            let block = Self.memory(
                BITMEADOW_NVIDIA_MEMORY_CONTIGUOUS, on: device, client: client, control: control),
            let scattered = Self.memory(
                BITMEADOW_NVIDIA_MEMORY_SCATTERED, on: device, client: client, control: control)
        else { return nil }
        var context = bitmeadow_nvidia_context_dma_parameters()
        context.memory = block
        context.limit = Self.probeSize - 1
        context.flags = UInt32(BITMEADOW_NVIDIA_CONTEXT_DMA_FLAGS.rawValue)
        guard
            let contextDMA = Self.allocate(
                BITMEADOW_NVIDIA_CLASS_CONTEXT_DMA, in: device, client: client, on: control,
                &context)
        else { return nil }

        self.display = display
        self.control = control
        self.card = card
        self.client = client
        self.device = device
        self.contextDMA = contextDMA
        opened = true
        let answersBlock = isOneBlock(object: block)
        let answersScattered = isOneBlock(object: scattered)
        free(scattered)
        guard answersBlock, !answersScattered else { return nil }
    }

    deinit {
        close(card)
        close(control)
    }

    /// Whether the memory of the display device's GEM `handle` is one block
    /// of this GPU's video memory. False whenever the driver does not say so.
    func isReadable(_ handle: UInt32) -> Bool {
        let zone = Trace.beginZone("display.client_memory_check")
        defer { zone.end() }
        // The memory changes hands through a file of its own.
        let transfer = unsafe open("/dev/nvidiactl", O_RDWR | O_CLOEXEC)
        guard transfer >= 0 else { return false }
        defer { close(transfer) }
        guard bitmeadow_nvidia_drm_export_memory(display.fileDescriptor, handle, transfer) == 0
        else { return false }
        var parameters = bitmeadow_nvidia_import()
        parameters.descriptor = transfer
        parameters.type = UInt32(BITMEADOW_NVIDIA_OBJECT_TYPE_RM.rawValue)
        parameters.device = device
        parameters.parent = device
        parameters.object = nextImport.wrappingAdd(1, ordering: .relaxed).newValue
        guard
            Self.request(
                BITMEADOW_NVIDIA_CONTROL_IMPORT_OBJECT, of: client, client: client, on: control,
                &parameters)
        else { return false }
        defer { free(parameters.object) }
        return isOneBlock(object: parameters.object)
    }

    private func isOneBlock(object: UInt32) -> Bool {
        var map = bitmeadow_nvidia_map_dma()
        map.client = client
        map.device = device
        map.dma = contextDMA
        map.memory = object
        map.length = Self.pageSize
        guard unsafe bitmeadow_nvidia_rm_map_dma(control, &map) == 0, map.status == 0 else {
            return false
        }
        var unmap = bitmeadow_nvidia_unmap_dma()
        unmap.client = client
        unmap.device = device
        unmap.dma = contextDMA
        unmap.memory = object
        unmap.dma_offset = map.dma_offset
        _ = unsafe bitmeadow_nvidia_rm_unmap_dma(control, &unmap)
        return true
    }

    private func free(_ object: UInt32) {
        var request = bitmeadow_nvidia_free()
        request.client = client
        request.parent = device
        request.object = object
        _ = unsafe bitmeadow_nvidia_rm_free(control, &request)
    }

    /// Video memory placed as `placement` asks.
    private static func memory(
        _ placement: BitmeadowNvidiaConstant, on device: UInt32, client: UInt32, control: Int32
    ) -> UInt32? {
        var parameters = bitmeadow_nvidia_memory_parameters()
        // Any number but zero, which the driver refuses.
        parameters.owner = 1
        parameters.size = probeSize
        parameters.attributes = UInt32(placement.rawValue)
        return allocate(
            BITMEADOW_NVIDIA_CLASS_VIDEO_MEMORY, in: device, client: client, on: control,
            &parameters)
    }

    private static func allocate<Parameters: BitwiseCopyable>(
        _ kind: BitmeadowNvidiaConstant, in parent: UInt32, client: UInt32, on control: Int32,
        _ parameters: inout Parameters
    ) -> UInt32? {
        withUnsafeMutablePointer(to: &parameters) {
            unsafe allocate(
                kind, in: parent, client: client, on: control, UnsafeMutableRawPointer($0),
                size: MemoryLayout<Parameters>.size)
        }
    }

    /// An object of the driver's, by the name the driver gives it.
    private static func allocate(
        _ kind: BitmeadowNvidiaConstant, in parent: UInt32, client: UInt32, on control: Int32,
        _ parameters: UnsafeMutableRawPointer?, size: Int
    ) -> UInt32? {
        var request = bitmeadow_nvidia_alloc()
        request.client = client
        request.parent = parent
        request.object_class = UInt32(kind.rawValue)
        request.parameters = UInt64(UInt(bitPattern: parameters))
        request.parameters_size = UInt32(size)
        guard unsafe bitmeadow_nvidia_rm_alloc(control, &request) == 0, request.status == 0 else {
            return nil
        }
        return request.object
    }

    private static func request<Parameters: BitwiseCopyable>(
        _ command: BitmeadowNvidiaConstant, of object: UInt32, client: UInt32, on control: Int32,
        _ parameters: inout Parameters
    ) -> Bool {
        withUnsafeMutablePointer(to: &parameters) {
            var request = bitmeadow_nvidia_control()
            request.client = client
            request.object = object
            request.command = UInt32(command.rawValue)
            request.parameters = UInt64(UInt(bitPattern: $0))
            request.parameters_size = UInt32(MemoryLayout<Parameters>.size)
            return unsafe bitmeadow_nvidia_rm_control(control, &request) == 0 && request.status == 0
        }
    }

    /// The number of the card's `/dev/nvidia` file, which the driver lists by
    /// the card's PCI address.
    private static func cardMinor(of display: DrmDeviceLifetime) -> UInt32? {
        var found: drmDevicePtr?
        guard unsafe drmGetDevice2(display.fileDescriptor, 0, &found) == 0,
            let node = unsafe found
        else { return nil }
        defer { unsafe drmFreeDevice(&found) }
        guard unsafe node.pointee.bustype == DRM_BUS_PCI, let pci = unsafe node.pointee.businfo.pci
        else { return nil }
        func hex(_ value: some BinaryInteger, _ digits: Int) -> String {
            let text = String(value, radix: 16)
            return String(repeating: "0", count: max(0, digits - text.count)) + text
        }
        let address =
            unsafe hex(pci.pointee.domain, 4) + ":" + hex(pci.pointee.bus, 2) + ":"
            + hex(pci.pointee.dev, 2) + "." + hex(pci.pointee.func, 1)
        let list = unsafe open(
            "/proc/driver/nvidia/gpus/\(address)/information", O_RDONLY | O_CLOEXEC)
        guard list >= 0 else { return nil }
        defer { close(list) }
        let text = String(unsafeUninitializedCapacity: 4096) { buffer in
            max(0, unsafe read(list, buffer.baseAddress, buffer.count))
        }
        let label = "Device Minor:"
        return text.split(separator: "\n").first { $0.hasPrefix(label) }.flatMap {
            UInt32($0.dropFirst(label.count).drop { $0 == " " || $0 == "\t" })
        }
    }
}
