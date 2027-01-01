import Foundation
import Glibc
import RenderModel
import Vulkan
import VulkanC

/// Collider enables the layer before instance creation and serializes the
/// selected fixtures. Each scope owns the only live instance and queue.
enum VulkanFrameCapture {
    static var enabled: Bool {
        unsafe getenv("BITMEADOW_RENDERDOC_DIRECTORY") != nil
            || getenv("BITMEADOW_NSIGHT_FRAME") != nil
    }

    private static func nsight<Result>(_ body: () throws -> Result) throws -> Result {
        guard let handle = unsafe dlopen("libngfx-capture-interception.so", RTLD_NOW | RTLD_NOLOAD)
        else { throw VulkanLaneTestFailure.requirement("Nsight capture layer is not loaded") }
        defer { unsafe dlclose(handle) }
        // NGFX_GraphicsCapture_Vulkan_Types.h defines all three V1 parameter
        // blocks as a single UInt32, the size and version packed together.
        typealias Call = @convention(c) (UnsafeMutablePointer<UInt32>) -> Int32
        func call(_ action: String) throws {
            let entry = "NGFX_GraphicsCapture_" + action + "Vulkan"
            guard let symbol = unsafe dlsym(handle, entry) else {
                throw VulkanLaneTestFailure.requirement("missing " + entry)
            }
            var version: UInt32 = (1 << 16) | 4
            let result = unsafe unsafeBitCast(symbol, to: Call.self)(&version)
            try requireTrue(result == 0, "\(entry) failed with \(result)")
        }
        try call("InitializeCaptureActivity")
        try call("StartCapture")
        let result: Result
        do {
            result = try body()
        } catch {
            try? call("StopCapture")
            throw error
        }
        try call("StopCapture")
        return result
    }

    /// Pair the replay with the actual Swift readback and the planner's
    /// disjoint rectangles. A nil write region means the entire target. `work`
    /// is what the native composer counted, by name.
    static func save(
        _ name: String, shown: [UInt8], copied: [UInt8] = [],
        repair: Region, written: Region?, work: [String: Int] = [:]
    ) throws {
        struct Record: Encodable {
            let repair: [[Int32]]
            let written: [[Int32]]?
            let work: [String: Int]
        }
        guard let directory = unsafe getenv("BITMEADOW_RENDERDOC_DIRECTORY") else { return }
        let root = URL(fileURLWithPath: unsafe String(cString: directory))
        func boxes(_ region: Region) -> [[Int32]] {
            region.rectangles.map { [$0.x, $0.y, $0.width, $0.height] }
        }
        let record = Record(repair: boxes(repair), written: written.map(boxes), work: work)
        try JSONEncoder().encode(record).write(to: root.appendingPathComponent(name + ".json"))
        try Data(shown).write(to: root.appendingPathComponent(name + ".rgba"))
        if !copied.isEmpty {
            try Data(copied).write(to: root.appendingPathComponent(name + "-copy.rgba"))
        }
    }

    static func record<Result>(
        _ name: String?, device: VulkanDeviceLifetime,
        target: (String, VkBorrowed<VK.Image>)? = nil,
        _ body: () throws -> Result
    ) throws -> Result {
        guard let name, enabled else { return try body() }
        let frame = unsafe getenv("BITMEADOW_NSIGHT_FRAME").map { unsafe String(cString: $0) }
        if let frame, frame != name { return try body() }
        // The validation instance enables VK_EXT_debug_utils. Resolve only
        // the test's commands, leaving the renderer's dispatch unchanged.
        guard let loader = unsafe device.instance.dispatch.vkGetDeviceProcAddr else {
            throw VulkanLaneTestFailure.requirement("missing Vulkan device loader")
        }
        let commands = unsafe VK.DeviceDispatch(
            device.handle,
            commands: [
                .vkQueueBeginDebugUtilsLabelEXT, .vkQueueEndDebugUtilsLabelEXT,
                .vkSetDebugUtilsObjectNameEXT,
            ],
            loader: loader)
        guard let begin = unsafe commands.vkQueueBeginDebugUtilsLabelEXT,
            let finish = unsafe commands.vkQueueEndDebugUtilsLabelEXT,
            let setName = unsafe commands.vkSetDebugUtilsObjectNameEXT
        else {
            throw VulkanLaneTestFailure.requirement("Frame capture requires VK_EXT_debug_utils")
        }
        if let (title, image) = target {
            try requireTrue(image.belongs(to: device), "foreign capture image \(title)")
            let status = title.withCString { text in
                var info = unsafe VkDebugUtilsObjectNameInfoEXT()
                unsafe info.sType = VK_STRUCTURE_TYPE_DEBUG_UTILS_OBJECT_NAME_INFO_EXT
                unsafe info.objectType = VK_OBJECT_TYPE_IMAGE
                unsafe info.objectHandle = UInt64(UInt(bitPattern: image.handle.raw))
                unsafe info.pObjectName = text
                return unsafe setName(device.handle, &info)
            }
            try requireTrue(status == VK_SUCCESS, "could not name \(title)")
        }
        func labeled() throws -> Result {
            name.withCString { text in
                var label = unsafe VkDebugUtilsLabelEXT()
                unsafe label.sType = VK_STRUCTURE_TYPE_DEBUG_UTILS_LABEL_EXT
                unsafe label.pLabelName = text
                unsafe begin(device.graphicsQueue.raw, &label)
            }
            defer { unsafe finish(device.graphicsQueue.raw) }
            return try body()
        }
        if frame != nil { return try nsight(labeled) }
        guard let directory = unsafe getenv("BITMEADOW_RENDERDOC_DIRECTORY") else {
            throw VulkanLaneTestFailure.requirement("missing RenderDoc directory")
        }
        let path = unsafe String(cString: directory) + "/" + name
        guard let library = unsafe getenv("BITMEADOW_RENDERDOC_LIBRARY"),
            let handle = unsafe dlopen(library, RTLD_NOW | RTLD_NOLOAD)
        else {
            throw VulkanLaneTestFailure.requirement("RenderDoc capture layer is not loaded")
        }
        defer { unsafe dlclose(handle) }

        // renderdoc_app.h defines a versioned, append-only C function table.
        // API 1.4 guarantees slots 11 (path), 19/21 (start/end) and 24
        // (discard). Keep every call inside the library's borrowed lifetime.
        typealias GetAPI = @convention(c) (Int32, UnsafeMutablePointer<UnsafeRawPointer?>) -> Int32
        typealias SetPath = @convention(c) (UnsafePointer<CChar>) -> Void
        typealias Start = @convention(c) (UnsafeRawPointer?, UnsafeRawPointer?) -> Void
        typealias Finish = @convention(c) (UnsafeRawPointer?, UnsafeRawPointer?) -> UInt32
        var table: UnsafeRawPointer?
        guard let symbol = unsafe dlsym(handle, "RENDERDOC_GetAPI"),
            unsafe unsafeBitCast(symbol, to: GetAPI.self)(10400, &table) == 1,
            let api = unsafe table?.assumingMemoryBound(to: UnsafeRawPointer.self)
        else {
            throw VulkanLaneTestFailure.requirement("RenderDoc capture API 1.4 is unavailable")
        }
        let setPath = unsafe unsafeBitCast(api[11], to: SetPath.self)
        let start = unsafe unsafeBitCast(api[19], to: Start.self)
        let end = unsafe unsafeBitCast(api[21], to: Finish.self)
        let discard = unsafe unsafeBitCast(api[24], to: Finish.self)

        unsafe setPath(path)
        start(nil, nil)
        let result: Result
        do {
            result = try labeled()
        } catch {
            _ = discard(nil, nil)
            throw error
        }
        try requireTrue(end(nil, nil) == 1, "RenderDoc failed to capture \(name)")
        return result
    }
}
