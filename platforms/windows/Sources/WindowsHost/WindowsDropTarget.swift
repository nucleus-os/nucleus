// A window's OLE drop target: a drag from another application becomes an
// external drag in the scene. OLE calls the target on the window's thread,
// which initialized OLE as a single-threaded apartment. The data object
// lives only for the call that passes it, so the target names the drag's
// content types when it enters and reads the chosen one when it drops.

#if os(Windows)
import NucleusUI
import WindowsHostC
import WindowsTranslation
import WinSDK

@MainActor
@safe final class WindowsDropTarget {
    private let window: HWND
    private weak var scene: WindowScene?
    /// A screen pixel as a scene point.
    private let scenePoint: (POINTL) -> Point
    private nonisolated(unsafe) let slot: UnsafeMutablePointer<NucleusComSlot>
    /// The entered drag: its formats by content type, and what its source
    /// allows.
    private var formats: [String: UInt32] = [:]
    private var allowed: UInt32 = 0
    /// What a drop read, for the scene's payload providers.
    private var payloads: [String: [UInt8]] = [:]

    init(window: HWND, scene: WindowScene, scenePoint: @escaping (POINTL) -> Point) {
        unsafe self.window = window
        self.scene = scene
        self.scenePoint = scenePoint
        unsafe slot = WindowsCOM.slots([Self.vtable])
        unsafe WindowsCOM.bind(slot, count: 1, to: self)
    }

    deinit {
        unsafe slot.deallocate()
    }

    /// Receive drags. OLE holds a reference until `revoke`.
    func register() -> Bool {
        let target = unsafe WindowsCOM.interface(slot, of: self)
        defer { _ = unsafe WindowsCOM.release(target) }
        return unsafe nucleus_register_drop_target(window, target) >= 0
    }

    func revoke() {
        unsafe nucleus_revoke_drop_target(window)
        scene?.cancelDrag()
    }

    // MARK: IDropTarget

    private func enter(_ data: UnsafeMutableRawPointer?) {
        formats = unsafe data.map { unsafe Self.contentTypes($0) } ?? [:]
        payloads = [:]
    }

    private func over(keys: UInt32, at point: POINTL) -> UInt32 {
        guard let scene else { return 0 }
        return WindowsDragDrop.effect(
            scene.updateDrag(at: scenePoint(point))?.operation, allowed: allowed, keys: keys)
    }

    private func leave() {
        scene?.cancelDrag()
        formats = [:]
        payloads = [:]
    }

    private func drop(_ data: UnsafeMutableRawPointer?, keys: UInt32, at point: POINTL) -> UInt32 {
        guard let data = unsafe data, let scene else { return 0 }
        let location = scenePoint(point)
        let proposal = scene.updateDrag(at: location)
        let effect = WindowsDragDrop.effect(proposal?.operation, allowed: allowed, keys: keys)
        guard effect != 0, let proposal, let format = formats[proposal.contentType] else {
            leave()
            return 0
        }
        var size: SIZE_T = 0
        guard let bytes = unsafe nucleus_data_read(data, format, &size) else {
            leave()
            return 0
        }
        let read = unsafe Array(UnsafeRawBufferPointer(start: bytes, count: Int(size)))
        unsafe nucleus_data_free(bytes)
        payloads[proposal.contentType] = WindowsDragDrop.payload(
            read, contentType: proposal.contentType)
        Task { _ = await scene.drop(at: location) }
        return effect
    }

    /// Begin the scene's drag for what the entering drag offers, and the
    /// effect a drop where it entered would make.
    private func begin(_ keys: UInt32, at point: POINTL, effect: UInt32) -> UInt32 {
        guard let scene else { return 0 }
        allowed = effect
        let operations = WindowsDragDrop.operations(effect: effect)
        guard !formats.isEmpty, !operations.isEmpty else { return 0 }
        var providers: [String: DragSourceConfiguration.PayloadProvider] = [:]
        for contentType in formats.keys {
            providers[contentType] = { [weak self] in
                guard let payload = self?.payloads[contentType] else { throw DropFailure.unread }
                return payload
            }
        }
        guard
            scene.beginExternalDrag(
                source: DragSourceConfiguration(
                    payloadProviders: providers, allowedOperations: operations),
                at: scenePoint(point)) != nil
        else { return 0 }
        return over(keys: keys, at: point)
    }

    private enum DropFailure: Error { case unread }

    /// The content types `data` offers, by the format that carries each.
    private static func contentTypes(_ data: UnsafeMutableRawPointer) -> [String: UInt32] {
        var offered = [UInt32](repeating: 0, count: 64)
        let count = unsafe Int(nucleus_data_formats(data, &offered, Int32(offered.count)))
        var types: [String: UInt32] = [:]
        for format in offered.prefix(min(count, offered.count)) {
            if let type = WindowsDragDrop.contentType(format: format, name: name(of: format)) {
                types[type] = types[type] ?? format
            }
        }
        return types
    }

    private static func name(of format: UInt32) -> String? {
        var name = [UInt16](repeating: 0, count: 256)
        let length = unsafe GetClipboardFormatNameW(format, &name, Int32(name.count))
        return length > 0 ? String(decoding: name.prefix(Int(length)), as: UTF16.self) : nil
    }

    // MARK: Vtable

    private nonisolated static let dropTargetID = WindowsCOM.iid(
        0x0000_0122, 0, 0, (0xC0, 0, 0, 0, 0, 0, 0, 0x46))

    private nonisolated static func this(_ interface: UnsafeMutableRawPointer?) -> WindowsDropTarget
    {
        unsafe WindowsCOM.owner(interface, as: WindowsDropTarget.self)
    }

    private nonisolated(unsafe) static let vtable = unsafe makeVtable()

    private nonisolated static func makeVtable() -> UnsafeRawPointer {
        unsafe WindowsCOM.vtable(
            NucleusDropTargetVtbl(
                QueryInterface: { this, identifier, out in
                    guard let out = unsafe out, let identifier = unsafe identifier else {
                        return WindowsCOM.E_POINTER
                    }
                    let wanted = unsafe identifier.pointee
                    guard
                        WindowsCOM.same(wanted, WindowsCOM.unknownID)
                            || WindowsCOM.same(wanted, WindowsDropTarget.dropTargetID)
                    else {
                        unsafe out.pointee = nil
                        return WindowsCOM.E_NOINTERFACE
                    }
                    _ = unsafe WindowsCOM.addRef(this)
                    unsafe out.pointee = this
                    return S_OK
                },
                AddRef: { unsafe WindowsCOM.addRef($0) },
                Release: { unsafe WindowsCOM.release($0) },
                DragEnter: { this, data, keys, point, effect in
                    guard let effect = unsafe effect else { return WindowsCOM.E_POINTER }
                    let offered = unsafe effect.pointee
                    let target = unsafe WindowsDropTarget.this(this)
                    let data = Int(bitPattern: data)
                    unsafe effect.pointee = MainActor.assumeIsolated {
                        unsafe target.enter(UnsafeMutableRawPointer(bitPattern: data))
                        return target.begin(keys, at: point, effect: offered)
                    }
                    return S_OK
                },
                DragOver: { this, keys, point, effect in
                    guard let effect = unsafe effect else { return WindowsCOM.E_POINTER }
                    let target = unsafe WindowsDropTarget.this(this)
                    unsafe effect.pointee = MainActor.assumeIsolated {
                        target.over(keys: keys, at: point)
                    }
                    return S_OK
                },
                DragLeave: { this in
                    let target = unsafe WindowsDropTarget.this(this)
                    MainActor.assumeIsolated { target.leave() }
                    return S_OK
                },
                Drop: { this, data, keys, point, effect in
                    guard let effect = unsafe effect else { return WindowsCOM.E_POINTER }
                    let target = unsafe WindowsDropTarget.this(this)
                    let data = Int(bitPattern: data)
                    unsafe effect.pointee = MainActor.assumeIsolated {
                        unsafe target.drop(
                            UnsafeMutableRawPointer(bitPattern: data), keys: keys, at: point)
                    }
                    return S_OK
                }))
    }
}
#endif
