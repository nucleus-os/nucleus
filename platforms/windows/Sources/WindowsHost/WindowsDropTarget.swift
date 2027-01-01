// A window's OLE drop target: a drag from another application becomes an
// external drag in the scene. OLE calls the target on the window's thread,
// which initialized OLE as a single-threaded apartment. The data object
// lives only for the call that passes it, so the target names the drag's
// content types when it enters and reads the chosen one when it drops.

#if os(Windows)
import BitmeadowUI
import WindowsCOM
import WindowsTranslation
import WindowsUI
import WinSDK

@MainActor
@safe final class WindowsDropTarget: OLE.DropTargetImplementation {
    nonisolated let com = ComIdentity([OLE.dropTargetTable])
    private let window: HWND
    private weak var scene: WindowScene?
    /// A screen pixel as a scene point.
    private let scenePoint: (POINTL) -> Point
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
        com.bind(self)
    }

    /// Receive drags. OLE holds a reference until `revoke`.
    func register() -> Bool {
        let target = unsafe interface(OLE.dropTargetTable).assumingMemoryBound(
            to: IDropTarget.self)
        defer { _ = unsafe ComIdentity.release(target) }
        return unsafe RegisterDragDrop(window, target) >= 0
    }

    func revoke() {
        _ = unsafe RevokeDragDrop(window)
        scene?.cancelDrag()
    }

    // MARK: IDropTarget, which OLE calls on the window's thread

    nonisolated func dragEnter(
        dataObj: UnsafeMutablePointer<IDataObject>?, grfKeyState: UInt32, pt: POINTL,
        pdwEffect: UnsafeMutablePointer<UInt32>?
    ) -> HRESULT {
        guard let pdwEffect = unsafe pdwEffect else { return E_POINTER }
        let offered = unsafe pdwEffect.pointee
        let formats =
            unsafe dataObj.map { unsafe Self.contentTypes(UnsafeMutableRawPointer($0)) } ?? [:]
        unsafe pdwEffect.pointee = MainActor.assumeIsolated {
            enter(formats)
            return begin(grfKeyState, at: pt, effect: offered)
        }
        return S_OK
    }

    nonisolated func dragOver(
        grfKeyState: UInt32, pt: POINTL, pdwEffect: UnsafeMutablePointer<UInt32>?
    ) -> HRESULT {
        guard let pdwEffect = unsafe pdwEffect else { return E_POINTER }
        unsafe pdwEffect.pointee = MainActor.assumeIsolated { over(keys: grfKeyState, at: pt) }
        return S_OK
    }

    nonisolated func dragLeave() -> HRESULT {
        MainActor.assumeIsolated { leave() }
        return S_OK
    }

    nonisolated func drop(
        dataObj: UnsafeMutablePointer<IDataObject>?, grfKeyState: UInt32, pt: POINTL,
        pdwEffect: UnsafeMutablePointer<UInt32>?
    ) -> HRESULT {
        guard let pdwEffect = unsafe pdwEffect else { return E_POINTER }
        guard let dataObj = unsafe dataObj else {
            MainActor.assumeIsolated { leave() }
            unsafe pdwEffect.pointee = 0
            return S_OK
        }
        // OLE calls on the window's thread; the address crosses into its
        // actor, which takes its own reference.
        let address = Int(bitPattern: dataObj)
        unsafe pdwEffect.pointee = MainActor.assumeIsolated {
            let data = unsafe COM.DataObject(
                retaining: UnsafeMutableRawPointer(bitPattern: address)!)
            return drop(
                read: { format in Self.read(data, format: format) }, keys: grfKeyState, at: pt)
        }
        return S_OK
    }

    private func enter(_ formats: [String: UInt32]) {
        self.formats = formats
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

    /// Drop what `read` reads of the chosen format.
    private func drop(read: (UInt32) -> [UInt8]?, keys: UInt32, at point: POINTL) -> UInt32 {
        guard let scene else { return 0 }
        let location = scenePoint(point)
        let proposal = scene.updateDrag(at: location)
        let effect = WindowsDragDrop.effect(proposal?.operation, allowed: allowed, keys: keys)
        guard effect != 0, let proposal, let format = formats[proposal.contentType] else {
            leave()
            return 0
        }
        guard let read = read(format) else {
            leave()
            return 0
        }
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

    /// The content types `data` offers in global memory, by the format that
    /// carries each.
    private nonisolated static func contentTypes(_ raw: UnsafeMutableRawPointer) -> [String: UInt32]
    {
        let data = unsafe COM.DataObject(retaining: raw)
        guard let offered = try? data.enumFormatEtc(dwDirection: UInt32(DATADIR_GET.rawValue))
        else { return [:] }
        var types: [String: UInt32] = [:]
        var format = unsafe FORMATETC()
        var fetched: UInt32 = 0
        while (try? unsafe offered.next(celt: 1, rgelt: &format, pceltFetched: &fetched)) != nil,
            fetched == 1
        {
            if let device = unsafe format.ptd { unsafe CoTaskMemFree(device) }
            guard unsafe format.tymed & UInt32(TYMED_HGLOBAL.rawValue) != 0,
                unsafe format.dwAspect == UInt32(DVASPECT_CONTENT.rawValue)
            else { continue }
            let clipboard = UInt32(unsafe format.cfFormat)
            if let type = WindowsDragDrop.contentType(format: clipboard, name: name(of: clipboard))
            {
                types[type] = types[type] ?? clipboard
            }
        }
        return types
    }

    /// A copy of what `data` holds in `format` in global memory.
    private nonisolated static func read(_ data: borrowing COM.DataObject, format: UInt32)
        -> [UInt8]?
    {
        var request = unsafe FORMATETC(
            cfFormat: CLIPFORMAT(truncatingIfNeeded: format), ptd: nil,
            dwAspect: UInt32(DVASPECT_CONTENT.rawValue), lindex: -1,
            tymed: UInt32(TYMED_HGLOBAL.rawValue))
        var medium = unsafe STGMEDIUM()
        guard (try? unsafe data.getData(pformatetcIn: &request, pmedium: &medium)) != nil else {
            return nil
        }
        defer { unsafe ReleaseStgMedium(&medium) }
        guard unsafe medium.tymed == UInt32(TYMED_HGLOBAL.rawValue),
            let global = unsafe medium.hGlobal, let bytes = unsafe GlobalLock(global)
        else { return nil }
        defer { _ = unsafe GlobalUnlock(global) }
        return unsafe Array(UnsafeRawBufferPointer(start: bytes, count: Int(GlobalSize(global))))
    }

    private nonisolated static func name(of format: UInt32) -> String? {
        var name = [UInt16](repeating: 0, count: 256)
        let length = unsafe GetClipboardFormatNameW(format, &name, Int32(name.count))
        return length > 0 ? String(decoding: name.prefix(Int(length)), as: UTF16.self) : nil
    }
}
#endif
