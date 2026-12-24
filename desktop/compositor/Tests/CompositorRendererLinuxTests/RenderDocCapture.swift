import Foundation
import Glibc
import RenderModel
import Vulkan
import VulkanC

/// Collider enables the layer before instance creation and serializes the
/// selected fixtures. Each scope owns the only live instance and queue.
enum RenderDocCapture {
    static var enabled: Bool { unsafe getenv("NUCLEUS_RENDERDOC_DIRECTORY") != nil }

    /// Pair the replay with the actual Swift readback and the planner's
    /// disjoint rectangles. A nil write region means the entire target.
    static func save(
        _ name: String, shown: [UInt8], copied: [UInt8] = [],
        repair: Region, written: Region?
    ) throws {
        guard let directory = unsafe getenv("NUCLEUS_RENDERDOC_DIRECTORY") else { return }
        let root = URL(fileURLWithPath: unsafe String(cString: directory))
        func boxes(_ region: Region) -> [[Int32]] {
            region.rectangles.map { [$0.x, $0.y, $0.width, $0.height] }
        }
        var regions = ["repair": boxes(repair)]
        regions["written"] = written.map(boxes)
        try JSONEncoder().encode(regions).write(to: root.appendingPathComponent(name + ".json"))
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
        guard let name, let directory = unsafe getenv("NUCLEUS_RENDERDOC_DIRECTORY") else {
            return try body()
        }
        let path = unsafe String(cString: directory) + "/" + name
        guard let library = unsafe getenv("NUCLEUS_RENDERDOC_LIBRARY"),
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
            throw VulkanLaneTestFailure.requirement("RenderDoc requires VK_EXT_debug_utils")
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
        unsafe setPath(path)
        start(nil, nil)
        name.withCString { text in
            var label = unsafe VkDebugUtilsLabelEXT()
            unsafe label.sType = VK_STRUCTURE_TYPE_DEBUG_UTILS_LABEL_EXT
            unsafe label.pLabelName = text
            unsafe begin(device.graphicsQueue.raw, &label)
        }
        let result: Result
        do {
            result = try body()
        } catch {
            unsafe finish(device.graphicsQueue.raw)
            _ = discard(nil, nil)
            throw error
        }
        unsafe finish(device.graphicsQueue.raw)
        try requireTrue(end(nil, nil) == 1, "RenderDoc failed to capture \(name)")
        return result
    }
}
