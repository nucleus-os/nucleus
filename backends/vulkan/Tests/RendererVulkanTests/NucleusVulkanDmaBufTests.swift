internal import DmaBufLayout
import Glibc
import Renderer
internal import NucleusSynchronization
import Testing
import Vulkan
import VulkanC

@testable import RendererVulkan

private enum DmaBufImportFailure: Sendable {
    case none
    case createImage
    case memoryProperties
    case allocateMemory
    case bindMemory
}

private enum FakeDmaBufImporter {
    struct State: Sendable {
        var failure = DmaBufImportFailure.none
        var events: [String] = []
    }

    static let state = Lock(State())
    /// These sentinel handles and callbacks form a test-only Vulkan driver
    /// boundary. Callbacks obey Vulkan's output-pointer contracts, and a
    /// successful memory import consumes the supplied descriptor exactly once.
    static var image: OpaquePointer {
        unsafe OpaquePointer(bitPattern: 0x1111)!
    }
    static var memory: OpaquePointer {
        unsafe OpaquePointer(bitPattern: 0x2222)!
    }

    static func reset(failure: DmaBufImportFailure) {
        state.withLock {
            $0.failure = failure
            $0.events.removeAll(keepingCapacity: true)
        }
    }

    static var events: [String] {
        state.withLock(\.events)
    }

    static var operations: DmaBufImportOperations {
        unsafe DmaBufImportOperations(
            createImage: { _, _, _, output in
                let failure = FakeDmaBufImporter.state.withLock {
                    $0.events.append("create-image")
                    return $0.failure
                }
                guard failure != .createImage else {
                    return VK_ERROR_OUT_OF_DEVICE_MEMORY
                }
                unsafe output?.pointee = FakeDmaBufImporter.image
                return VK_SUCCESS
            },
            destroyImage: { _, _, _ in
                FakeDmaBufImporter.state.withLock {
                    $0.events.append("destroy-image")
                }
            },
            allocateMemory: { _, info, _, output in
                let failure = FakeDmaBufImporter.state.withLock {
                    $0.events.append("allocate-memory")
                    return $0.failure
                }
                guard failure != .allocateMemory else {
                    return VK_ERROR_OUT_OF_DEVICE_MEMORY
                }
                guard
                    let importInfo = unsafe info?.pointee.pNext?
                        .assumingMemoryBound(to: VkImportMemoryFdInfoKHR.self)
                else { return VK_ERROR_INVALID_EXTERNAL_HANDLE }
                // A successful Vulkan fd import consumes ownership.
                _ = close(unsafe importInfo.pointee.fd)
                unsafe output?.pointee = FakeDmaBufImporter.memory
                return VK_SUCCESS
            },
            freeMemory: { _, _, _ in
                FakeDmaBufImporter.state.withLock {
                    $0.events.append("free-memory")
                }
            },
            bindImageMemory: { _, _, _, _ in
                let failure = FakeDmaBufImporter.state.withLock {
                    $0.events.append("bind-memory")
                    return $0.failure
                }
                return failure == .bindMemory
                    ? VK_ERROR_INVALID_EXTERNAL_HANDLE
                    : VK_SUCCESS
            },
            bindImageMemory2: { _, _, _ in
                VK_ERROR_FEATURE_NOT_PRESENT
            },
            getMemoryFdProperties: { _, _, _, properties in
                let failure = FakeDmaBufImporter.state.withLock {
                    $0.events.append("memory-properties")
                    return $0.failure
                }
                guard failure != .memoryProperties else {
                    return VK_ERROR_INVALID_EXTERNAL_HANDLE
                }
                unsafe properties?.pointee.memoryTypeBits = 1
                return VK_SUCCESS
            },
            getImageMemoryRequirements: { _, _, requirements in
                FakeDmaBufImporter.state.withLock {
                    $0.events.append("memory-requirements")
                }
                unsafe requirements?.pointee.size = 4_096
                unsafe requirements?.pointee.alignment = 4_096
                unsafe requirements?.pointee.memoryTypeBits = 1
            },
            getImageMemoryRequirements2: { _, _, _ in })
    }
}

@Suite(.serialized) struct NucleusVulkanDmaBufTests {
    @Test func linearLayoutRejectsTruncationAndOverflow() {
        func valid(_ pitch: UInt64, offset: UInt64 = 0, width: UInt32 = 16) -> Bool {
            DmaBufImageDescriptor(
                fd: 5, width: width, height: 3, drmFormat: DrmFourcc.xrgb8888, modifier: 0,
                planes: [DmaBufPlane(offset: offset, rowPitch: pitch)]
            ).hasValidLayout
        }
        #expect(valid(64))
        #expect(valid(80, offset: 16))
        #expect(!valid(63))
        #expect(!valid(.max))
        #expect(!valid(64, offset: UInt64.max - 190))
        #expect(!valid(1 << 34, width: .max))
    }

    @Test func aPlanarLayoutIsCheckedPlaneByPlane() {
        func valid(_ planes: [DmaBufPlane], format: UInt32 = DrmFourcc.nv12) -> Bool {
            DmaBufImageDescriptor(
                fd: 5, width: 15, height: 3, drmFormat: format, modifier: 0, planes: planes
            ).hasValidLayout
        }
        let luma = DmaBufPlane(offset: 0, rowPitch: 16)
        #expect(valid([luma, DmaBufPlane(offset: 48, rowPitch: 16)]))
        #expect(!valid([luma]))
        #expect(!valid([luma, DmaBufPlane(offset: 48, rowPitch: 15)]))
        #expect(!valid([luma, DmaBufPlane(offset: UInt64.max - 31, rowPitch: 16)]))
        #expect(!valid([luma, luma], format: DrmFourcc.p010))
    }

    @Test func importFailureClosesDescriptorsBeforeAnyVulkanCall() {
        let descriptor = descriptorWithPipe()
        defer { _ = close(descriptor.writeFD) }

        if let unexpected = importDmaBufImage(
            device: fakeDevice,
            operations: nil,
            descriptor: descriptor.value)
        {
            Issue.record("missing Vulkan operations unexpectedly imported an image")
            _ = consume unexpected
        }
        #expect(readerClosed(descriptor.writeFD))
    }

    @Test func unsupportedFourccClosesDescriptorsBeforeAnyVulkanCall() {
        let descriptor = descriptorWithPipe(format: 0xffff_ffff)
        defer { _ = close(descriptor.writeFD) }
        FakeDmaBufImporter.reset(failure: .none)

        if let unexpected = importDmaBufImage(
            device: fakeDevice,
            operations: FakeDmaBufImporter.operations,
            descriptor: descriptor.value)
        {
            Issue.record("unsupported DRM fourcc unexpectedly imported an image")
            _ = consume unexpected
        }
        #expect(FakeDmaBufImporter.events.isEmpty)
        #expect(readerClosed(descriptor.writeFD))
    }

    @Test func eachVulkanFailureRollsBackAcquiredResources() throws {
        let cases: [(DmaBufImportFailure, [String])] = [
            (.createImage, ["create-image"]),
            (
                .memoryProperties,
                [
                    "create-image", "memory-requirements", "memory-properties",
                    "destroy-image",
                ]
            ),
            (
                .allocateMemory,
                [
                    "create-image", "memory-requirements", "memory-properties",
                    "allocate-memory", "destroy-image",
                ]
            ),
            (
                .bindMemory,
                [
                    "create-image", "memory-requirements", "memory-properties",
                    "allocate-memory", "bind-memory", "free-memory",
                    "destroy-image",
                ]
            ),
        ]

        for (failure, expectedEvents) in cases {
            let descriptor = descriptorWithPipe()
            defer { _ = close(descriptor.writeFD) }
            FakeDmaBufImporter.reset(failure: failure)
            if let unexpected = importDmaBufImage(
                device: fakeDevice,
                operations: FakeDmaBufImporter.operations,
                descriptor: descriptor.value)
            {
                Issue.record("injected Vulkan failure unexpectedly imported an image")
                _ = consume unexpected
            }
            #expect(FakeDmaBufImporter.events == expectedEvents)
            #expect(readerClosed(descriptor.writeFD))
        }
    }

    @Test func successfulImportTransfersFdAndDestroysImageBeforeMemory() throws {
        let descriptor = descriptorWithPipe()
        defer { _ = close(descriptor.writeFD) }
        FakeDmaBufImporter.reset(failure: .none)
        do {
            guard
                let image = importDmaBufImage(
                    device: fakeDevice,
                    operations: FakeDmaBufImporter.operations,
                    descriptor: descriptor.value)
            else {
                Issue.record("valid injected Vulkan import failed")
                return
            }
            let importedExpectedHandle =
                unsafe image.handle.raw == FakeDmaBufImporter.image
            #expect(importedExpectedHandle)
            #expect(readerClosed(descriptor.writeFD))
        }
        #expect(
            FakeDmaBufImporter.events == [
                "create-image", "memory-requirements", "memory-properties",
                "allocate-memory", "bind-memory", "destroy-image", "free-memory",
            ])
    }

    @Test func invalidAndPartiallyAliasedPlaneLayoutsCloseEveryUniqueFd() {
        var pipes = [
            [Int32](repeating: -1, count: 2),
            [Int32](repeating: -1, count: 2),
        ]
        let firstPipeCreated = unsafe pipe(&pipes[0]) == 0
        let secondPipeCreated = unsafe pipe(&pipes[1]) == 0
        #expect(firstPipeCreated)
        #expect(secondPipeCreated)
        defer {
            _ = close(pipes[0][1])
            _ = close(pipes[1][1])
        }
        let descriptor = DmaBufImageDescriptor(
            fd: pipes[0][0],
            width: 16,
            height: 16,
            drmFormat: DrmFourcc.xrgb8888,
            modifier: 0,
            planes: [
                DmaBufPlane(fd: pipes[0][0], offset: 0, rowPitch: 64),
                DmaBufPlane(fd: pipes[0][0], offset: 1_024, rowPitch: 32),
                DmaBufPlane(fd: pipes[1][0], offset: 1_536, rowPitch: 32),
            ])
        FakeDmaBufImporter.reset(failure: .none)

        if let unexpected = importDmaBufImage(
            device: fakeDevice,
            operations: FakeDmaBufImporter.operations,
            descriptor: descriptor)
        {
            Issue.record("partially aliased plane layout was accepted")
            _ = consume unexpected
        }
        #expect(FakeDmaBufImporter.events.isEmpty)
        #expect(readerClosed(pipes[0][1]))
        #expect(readerClosed(pipes[1][1]))
    }

    /// A device lifetime over fake handles whose dispatch resolves no entry
    /// point, so releasing it calls nothing: the fake operations stand in for
    /// the device.
    private var fakeDevice: VulkanDeviceLifetime {
        let instance = unsafe VulkanInstanceLifetime(
            adopting: OpaquePointer(bitPattern: 0x1111)!,
            dispatch: VK.InstanceDispatch(nil, commands: [], loader: { _, _ in nil }),
            destroy: { _, _ in })
        return unsafe VulkanDeviceLifetime(
            adopting: OpaquePointer(bitPattern: 0x3333)!,
            dispatch: VK.DeviceDispatch(nil, commands: [], loader: { _, _ in nil }),
            destroy: { _, _ in }, instance: instance,
            physicalDevice: OpaquePointer(bitPattern: 0x2222)!,
            graphicsQueue: OpaquePointer(bitPattern: 0x4444)!, graphicsQueueFamily: 0)
    }

    // Another suite can reuse the descriptor number immediately after close.
    // The retained writer identifies this pipe even after that reuse.
    private func readerClosed(_ writer: Int32) -> Bool {
        var status = pollfd(fd: writer, events: 0, revents: 0)
        return unsafe poll(&status, 1, 0) == 1 && status.revents & Int16(POLLERR) != 0
    }

    private func descriptorWithPipe(format: UInt32 = DrmFourcc.xrgb8888) -> (
        value: DmaBufImageDescriptor,
        writeFD: Int32
    ) {
        var descriptors = [Int32](repeating: -1, count: 2)
        precondition(unsafe pipe(&descriptors) == 0)
        return (
            DmaBufImageDescriptor(
                fd: descriptors[0],
                width: 16,
                height: 16,
                drmFormat: format,
                modifier: 0,
                planes: [
                    DmaBufPlane(offset: 0, rowPitch: 64)
                ]),
            descriptors[1]
        )
    }
}
