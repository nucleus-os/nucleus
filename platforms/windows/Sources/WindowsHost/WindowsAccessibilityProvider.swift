// UI Automation providers for a window's accessibility tree. UI Automation
// calls a server-side provider from any thread, so each provider answers
// from the snapshot the window last published, held under a lock, and
// sends actions to the main actor without waiting for them.
//
// Each provider is a COM object as `WindowsCOM` describes: one slot per
// interface it implements.

#if os(Windows)
import NucleusSynchronization
import NucleusUI
import WindowsHostC
import WindowsTranslation
import WinSDK

/// What the providers of one window answer from.
@safe final class WindowsAccessibilityTree: Sendable {
    fileprivate struct State {
        var snapshot = AccessibilityTreeSnapshot()
        /// The window's own node, which the HWND's fragment root shows.
        var root: AccessibilityID?
        /// The window's origin in the scene.
        var origin = Point.zero
        var scale = 1.0
    }

    private let state = Lock(State())
    private let windowAddress: Int
    private let send: @Sendable (AccessibilityActionRequest) -> Void

    /// `perform` runs on the main actor, after the provider has returned.
    init(window: HWND, perform: @escaping @MainActor (AccessibilityActionRequest) -> Void) {
        windowAddress = Int(bitPattern: window)
        send = { request in Task { @MainActor in perform(request) } }
    }

    fileprivate var window: HWND { unsafe HWND(bitPattern: windowAddress)! }

    /// Answer from a newly published tree.
    @MainActor
    func update(
        _ snapshot: AccessibilityTreeSnapshot, root: AccessibilityID, origin: Point, scale: Double
    ) {
        state.withLock { state in
            state = State(snapshot: snapshot, root: root, origin: origin, scale: scale)
        }
    }

    fileprivate func read() -> State { state.withLock { $0 } }

    fileprivate func perform(_ request: AccessibilityActionRequest) { send(request) }

    /// Where the client area's origin shows on the screen.
    fileprivate func clientOrigin() -> (x: Int32, y: Int32) {
        var point = POINT(x: 0, y: 0)
        _ = unsafe ClientToScreen(window, &point)
        return (point.x, point.y)
    }

    /// The fragment root the window hosts, retained for the caller.
    func rootProvider() -> UnsafeMutablePointer<IRawElementProviderSimple> {
        unsafe WindowsAccessibilityElement(tree: self, id: nil).interface(.simple)
            .assumingMemoryBound(to: IRawElementProviderSimple.self)
    }

    /// Tell UI Automation's clients that `id` took focus.
    @MainActor
    func raiseFocus(_ id: AccessibilityID) {
        let provider = unsafe WindowsAccessibilityElement(tree: self, id: id).interface(.simple)
        _ = unsafe UiaRaiseAutomationEvent(
            provider.assumingMemoryBound(to: IRawElementProviderSimple.self),
            WindowsAccessibilityElement.focusChangedEvent)
        unsafe WindowsAccessibilityElement.release(provider)
    }
}

@safe final class WindowsAccessibilityElement: Sendable {
    /// The interfaces an element implements, in slot order.
    fileprivate enum Interface: Int, CaseIterable {
        case simple, fragment, fragmentRoot, invoke, value, toggle, rangeValue, expandCollapse
    }

    static let focusChangedEvent: Int32 = 20005

    private let tree: WindowsAccessibilityTree
    /// The node this element shows; nil for the window's fragment root,
    /// whose node the tree names.
    private let id: AccessibilityID?
    private nonisolated(unsafe) let slots: UnsafeMutablePointer<NucleusComSlot>

    fileprivate init(tree: WindowsAccessibilityTree, id: AccessibilityID?) {
        self.tree = tree
        self.id = id
        unsafe slots = WindowsCOM.slots(Self.vtables)
        unsafe WindowsCOM.bind(slots, count: Self.vtables.count, to: self)
    }

    deinit {
        unsafe slots.deallocate()
    }

    /// An interface pointer that holds one reference.
    fileprivate func interface(_ interface: Interface) -> UnsafeMutableRawPointer {
        unsafe WindowsCOM.interface(slots + interface.rawValue, of: self)
    }

    fileprivate static func release(_ interface: UnsafeMutableRawPointer) {
        _ = unsafe WindowsCOM.release(interface)
    }

    // MARK: Resolution

    /// The snapshot, the window's node, and this element's node in it.
    private func resolve() -> (
        state: WindowsAccessibilityTree.State, root: AccessibilityID,
        node: AccessibilityNodeSnapshot
    )? {
        let state = tree.read()
        guard let root = state.root, let node = state.snapshot.nodes[id ?? root] else { return nil }
        return (state, root, node)
    }

    /// The element for `target`: the fragment root for the window's node.
    private func element(_ target: AccessibilityID, root: AccessibilityID)
        -> WindowsAccessibilityElement
    {
        WindowsAccessibilityElement(tree: tree, id: target == root ? nil : target)
    }

    private func perform(_ action: AccessibilityAction, text: String? = nil, value: Double? = nil)
        -> HRESULT
    {
        guard let (_, _, node) = resolve() else { return Self.elementNotAvailable }
        guard node.state.contains(.enabled) else { return Self.elementNotEnabled }
        guard node.actions.contains(action) else { return Self.invalidOperation }
        tree.perform(
            AccessibilityActionRequest(target: node.id, action: action, text: text, value: value))
        return S_OK
    }

    private static let elementNotEnabled = HRESULT(bitPattern: 0x8004_0200)
    private static let elementNotAvailable = HRESULT(bitPattern: 0x8004_0201)
    private static let invalidOperation = HRESULT(bitPattern: 0x8013_1509)

    // MARK: IUnknown

    /// `iid` arrives by reference, which Swift reads as a value.
    private func queryInterface(
        _ wanted: IID, _ out: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
    )
        -> HRESULT
    {
        guard let out = unsafe out else { return WindowsCOM.E_POINTER }
        unsafe out.pointee = nil
        let interface: Interface? =
            switch true {
            case WindowsCOM.same(wanted, WindowsCOM.unknownID),
                WindowsCOM.same(wanted, Self.simpleID):
                .simple
            case WindowsCOM.same(wanted, Self.fragmentID): .fragment
            case WindowsCOM.same(wanted, Self.fragmentRootID) where id == nil: .fragmentRoot
            case WindowsCOM.same(wanted, Self.invokeID): .invoke
            case WindowsCOM.same(wanted, Self.valueID): .value
            case WindowsCOM.same(wanted, Self.toggleID): .toggle
            case WindowsCOM.same(wanted, Self.rangeValueID): .rangeValue
            case WindowsCOM.same(wanted, Self.expandCollapseID): .expandCollapse
            default: nil
            }
        guard let interface else { return WindowsCOM.E_NOINTERFACE }
        unsafe out.pointee = self.interface(interface)
        return S_OK
    }

    // MARK: IRawElementProviderSimple

    private func patternProvider(
        _ pattern: Int32, _ out: UnsafeMutablePointer<UnsafeMutablePointer<IUnknown>?>?
    )
        -> HRESULT
    {
        guard let out = unsafe out else { return WindowsCOM.E_POINTER }
        unsafe out.pointee = nil
        guard id != nil, let (_, _, node) = resolve(),
            let pattern = WindowsAccessibilityPattern(rawValue: pattern),
            WindowsAccessibility.patterns(node).contains(pattern)
        else { return S_OK }
        let interface: Interface =
            switch pattern {
            case .invoke: .invoke
            case .value: .value
            case .rangeValue: .rangeValue
            case .expandCollapse: .expandCollapse
            case .toggle: .toggle
            }
        unsafe out.pointee = self.interface(interface).assumingMemoryBound(to: IUnknown.self)
        return S_OK
    }

    private func propertyValue(_ property: Int32, _ out: UnsafeMutablePointer<VARIANT>?) -> HRESULT
    {
        guard let out = unsafe out else { return WindowsCOM.E_POINTER }
        unsafe nucleus_variant_empty(out)
        guard let (_, _, node) = resolve(),
            let value = WindowsAccessibility.property(property, of: node)
        else { return S_OK }
        switch value {
        case .int(let value): unsafe nucleus_variant_int(out, value)
        case .bool(let value): unsafe nucleus_variant_bool(out, value)
        case .string(let value):
            let stored = value.withCString(encodedAs: UTF16.self) {
                unsafe nucleus_variant_string(out, $0)
            }
            if !stored { return WindowsCOM.E_OUTOFMEMORY }
        }
        return S_OK
    }

    private func hostProvider(
        _ out: UnsafeMutablePointer<UnsafeMutablePointer<IRawElementProviderSimple>?>?
    )
        -> HRESULT
    {
        guard let out = unsafe out else { return WindowsCOM.E_POINTER }
        unsafe out.pointee = nil
        // The fragment root's window supplies what UI Automation knows of
        // every window: its frame, title bar and process.
        guard id == nil else { return S_OK }
        return unsafe UiaHostProviderFromHwnd(tree.window, out)
    }

    // MARK: IRawElementProviderFragment

    private func navigate(
        _ direction: Int32, _ out: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
    ) -> HRESULT {
        guard let out = unsafe out else { return WindowsCOM.E_POINTER }
        unsafe out.pointee = nil
        guard let direction = WindowsAccessibilityDirection(rawValue: direction),
            let (state, root, node) = resolve(),
            let target = WindowsAccessibility.navigate(
                from: node.id, direction, root: root, in: state.snapshot)
        else { return S_OK }
        unsafe out.pointee = element(target, root: root).interface(.fragment)
        return S_OK
    }

    private func runtimeID(_ out: UnsafeMutablePointer<UnsafeMutablePointer<SAFEARRAY>?>?)
        -> HRESULT
    {
        guard let out = unsafe out else { return WindowsCOM.E_POINTER }
        unsafe out.pointee = nil
        // The fragment root takes its window's runtime ID.
        guard let id else { return S_OK }
        let values = WindowsAccessibility.runtimeID(id)
        guard let array = unsafe nucleus_int_array(values, Int32(values.count)) else {
            return WindowsCOM.E_OUTOFMEMORY
        }
        unsafe out.pointee = array
        return S_OK
    }

    private func boundingRectangle(_ out: UnsafeMutablePointer<UiaRect>?) -> HRESULT {
        guard let out = unsafe out else { return WindowsCOM.E_POINTER }
        unsafe out.pointee = UiaRect(left: 0, top: 0, width: 0, height: 0)
        // The window supplies the fragment root's bounds.
        guard id != nil, let (state, _, node) = resolve() else { return S_OK }
        let rect = WindowsAccessibility.screenRect(
            node.frameInScene, window: state.origin, client: tree.clientOrigin(), scale: state.scale
        )
        unsafe out.pointee = UiaRect(
            left: rect.left, top: rect.top, width: rect.width, height: rect.height)
        return S_OK
    }

    private func fragmentRoot(_ out: UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> HRESULT {
        guard let out = unsafe out else { return WindowsCOM.E_POINTER }
        unsafe out.pointee = WindowsAccessibilityElement(tree: tree, id: nil).interface(
            .fragmentRoot)
        return S_OK
    }

    // MARK: IRawElementProviderFragmentRoot

    private func element(
        atX x: Double, y: Double, _ out: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
    )
        -> HRESULT
    {
        guard let out = unsafe out else { return WindowsCOM.E_POINTER }
        unsafe out.pointee = nil
        guard let (state, root, _) = resolve() else { return S_OK }
        let point = WindowsAccessibility.scenePoint(
            x: x, y: y, window: state.origin, client: tree.clientOrigin(), scale: state.scale)
        let target = WindowsAccessibility.element(at: point, root: root, in: state.snapshot) ?? root
        unsafe out.pointee = element(target, root: root).interface(.fragment)
        return S_OK
    }

    private func focus(_ out: UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> HRESULT {
        guard let out = unsafe out else { return WindowsCOM.E_POINTER }
        unsafe out.pointee = nil
        guard let (state, root, _) = resolve(),
            let focused = WindowsAccessibility.focus(root: root, in: state.snapshot)
        else { return S_OK }
        unsafe out.pointee = element(focused, root: root).interface(.fragment)
        return S_OK
    }

    // MARK: Patterns

    private func node() -> AccessibilityNodeSnapshot? { resolve()?.node }

    private func value(_ out: UnsafeMutablePointer<BSTR?>?) -> HRESULT {
        guard let out = unsafe out else { return WindowsCOM.E_POINTER }
        guard let node = node() else { return Self.elementNotAvailable }
        let value = node.value ?? ""
        unsafe out.pointee = value.withCString(encodedAs: UTF16.self) { unsafe SysAllocString($0) }
        return unsafe out.pointee == nil ? WindowsCOM.E_OUTOFMEMORY : S_OK
    }

    private func setValue(_ text: UnsafePointer<WCHAR>?) -> HRESULT {
        guard let text = unsafe text else { return WindowsCOM.E_POINTER }
        return perform(.setText, text: unsafe String(decodingCString: text, as: UTF16.self))
    }

    /// Write a Win32 BOOL, which is 32 bits wide.
    private func flag(_ out: UnsafeMutableRawPointer?, _ body: (AccessibilityNodeSnapshot) -> Bool)
        -> HRESULT
    {
        guard let out = unsafe out else { return WindowsCOM.E_POINTER }
        guard let node = node() else { return Self.elementNotAvailable }
        unsafe out.storeBytes(of: Int32(body(node) ? 1 : 0), as: Int32.self)
        return S_OK
    }

    private func range(
        _ out: UnsafeMutablePointer<Double>?, _ body: (AccessibilityRangeValue) -> Double
    )
        -> HRESULT
    {
        guard let out = unsafe out else { return WindowsCOM.E_POINTER }
        guard let range = node()?.rangeValue else { return Self.elementNotAvailable }
        unsafe out.pointee = body(range)
        return S_OK
    }

    private func state(
        _ out: UnsafeMutablePointer<Int32>?, _ body: (AccessibilityNodeSnapshot) -> Int32
    )
        -> HRESULT
    {
        guard let out = unsafe out else { return WindowsCOM.E_POINTER }
        guard let node = node() else { return Self.elementNotAvailable }
        unsafe out.pointee = body(node)
        return S_OK
    }

    // MARK: Interface IDs

    private static let simpleID = WindowsCOM.iid(
        0xd6dd_68d1, 0x86fd, 0x4332, (0x86, 0x66, 0x9a, 0xbe, 0xde, 0xa2, 0xd2, 0x4c))
    private static let fragmentID = WindowsCOM.iid(
        0xf706_3da8, 0x8359, 0x439c, (0x92, 0x97, 0xbb, 0xc5, 0x29, 0x9a, 0x7d, 0x87))
    private static let fragmentRootID = WindowsCOM.iid(
        0x620c_e2a5, 0xab8f, 0x40a9, (0x86, 0xcb, 0xde, 0x3c, 0x75, 0x59, 0x9b, 0x58))
    private static let invokeID = WindowsCOM.iid(
        0x54fc_b24b, 0xe18e, 0x47a2, (0xb4, 0xd3, 0xec, 0xcb, 0xe7, 0x75, 0x99, 0xa2))
    private static let valueID = WindowsCOM.iid(
        0xc793_5180, 0x6fb3, 0x4201, (0xb1, 0x74, 0x7d, 0xf7, 0x3a, 0xdb, 0xf6, 0x4a))
    private static let toggleID = WindowsCOM.iid(
        0x56d0_0bd0, 0xc4f4, 0x433c, (0xa8, 0x36, 0x1a, 0x52, 0xa5, 0x7e, 0x08, 0x92))
    private static let rangeValueID = WindowsCOM.iid(
        0x36dc_7aef, 0x33e6, 0x4691, (0xaf, 0xe1, 0x2b, 0xe7, 0x27, 0x4b, 0x3d, 0x33))
    private static let expandCollapseID = WindowsCOM.iid(
        0xd847_d3a5, 0xcab0, 0x4a98, (0x8c, 0x32, 0xec, 0xb4, 0x5c, 0x59, 0xad, 0x24))

    // MARK: Vtables

    /// The element behind an interface pointer COM passes back.
    private static func this(_ interface: UnsafeMutableRawPointer?) -> WindowsAccessibilityElement {
        unsafe WindowsCOM.owner(interface, as: WindowsAccessibilityElement.self)
    }

    /// One vtable per interface, alive for the process.
    private nonisolated(unsafe) static let vtables = unsafe makeVtables()

    private static func makeVtables() -> [UnsafeRawPointer] {
        unsafe Interface.allCases.map { interface in
            switch interface {
            case .simple:
                unsafe WindowsCOM.vtable(
                    IRawElementProviderSimpleVtbl(
                        QueryInterface: {
                            unsafe WindowsAccessibilityElement.this($0).queryInterface($1, $2)
                        },
                        AddRef: { unsafe WindowsCOM.addRef($0) },
                        Release: {
                            unsafe WindowsCOM.release(UnsafeMutableRawPointer($0))
                        },
                        get_ProviderOptions: { _, out in
                            guard let out = unsafe out else {
                                return WindowsCOM.E_POINTER
                            }
                            unsafe out.pointee = ProviderOptions_ServerSideProvider
                            return S_OK
                        },
                        GetPatternProvider: {
                            unsafe WindowsAccessibilityElement.this($0).patternProvider($1, $2)
                        },
                        GetPropertyValue: {
                            unsafe WindowsAccessibilityElement.this($0).propertyValue($1, $2)
                        },
                        get_HostRawElementProvider: {
                            unsafe WindowsAccessibilityElement.this($0).hostProvider($1)
                        }))
            case .fragment:
                unsafe WindowsCOM.vtable(
                    IRawElementProviderFragmentVtbl(
                        QueryInterface: {
                            unsafe WindowsAccessibilityElement.this($0).queryInterface($1, $2)
                        },
                        AddRef: { unsafe WindowsCOM.addRef($0) },
                        Release: {
                            unsafe WindowsCOM.release(UnsafeMutableRawPointer($0))
                        },
                        Navigate: { this, direction, out in
                            unsafe WindowsAccessibilityElement.this(this).navigate(
                                Int32(truncatingIfNeeded: direction.rawValue),
                                UnsafeMutableRawPointer(out)?.assumingMemoryBound(
                                    to: UnsafeMutableRawPointer?.self))
                        },
                        GetRuntimeId: { unsafe WindowsAccessibilityElement.this($0).runtimeID($1) },
                        get_BoundingRectangle: {
                            unsafe WindowsAccessibilityElement.this($0).boundingRectangle($1)
                        },
                        GetEmbeddedFragmentRoots: { _, out in
                            unsafe out?.pointee = nil
                            return S_OK
                        },
                        SetFocus: { unsafe WindowsAccessibilityElement.this($0).perform(.focus) },
                        get_FragmentRoot: { this, out in
                            unsafe WindowsAccessibilityElement.this(this).fragmentRoot(
                                UnsafeMutableRawPointer(out)?.assumingMemoryBound(
                                    to: UnsafeMutableRawPointer?.self))
                        }))
            case .fragmentRoot:
                unsafe WindowsCOM.vtable(
                    IRawElementProviderFragmentRootVtbl(
                        QueryInterface: {
                            unsafe WindowsAccessibilityElement.this($0).queryInterface($1, $2)
                        },
                        AddRef: { unsafe WindowsCOM.addRef($0) },
                        Release: {
                            unsafe WindowsCOM.release(UnsafeMutableRawPointer($0))
                        },
                        ElementProviderFromPoint: { this, x, y, out in
                            unsafe WindowsAccessibilityElement.this(this).element(
                                atX: x, y: y,
                                UnsafeMutableRawPointer(out)?.assumingMemoryBound(
                                    to: UnsafeMutableRawPointer?.self))
                        },
                        GetFocus: { this, out in
                            unsafe WindowsAccessibilityElement.this(this).focus(
                                UnsafeMutableRawPointer(out)?.assumingMemoryBound(
                                    to: UnsafeMutableRawPointer?.self))
                        }))
            case .invoke:
                unsafe WindowsCOM.vtable(
                    IInvokeProviderVtbl(
                        QueryInterface: {
                            unsafe WindowsAccessibilityElement.this($0).queryInterface($1, $2)
                        },
                        AddRef: { unsafe WindowsCOM.addRef($0) },
                        Release: {
                            unsafe WindowsCOM.release(UnsafeMutableRawPointer($0))
                        },
                        Invoke: { unsafe WindowsAccessibilityElement.this($0).perform(.press) }))
            case .value:
                unsafe WindowsCOM.vtable(
                    IValueProviderVtbl(
                        QueryInterface: {
                            unsafe WindowsAccessibilityElement.this($0).queryInterface($1, $2)
                        },
                        AddRef: { unsafe WindowsCOM.addRef($0) },
                        Release: {
                            unsafe WindowsCOM.release(UnsafeMutableRawPointer($0))
                        },
                        SetValue: { unsafe WindowsAccessibilityElement.this($0).setValue($1) },
                        get_Value: { unsafe WindowsAccessibilityElement.this($0).value($1) },
                        get_IsReadOnly: {
                            unsafe WindowsAccessibilityElement.this($0).flag(
                                UnsafeMutableRawPointer($1)
                            ) { !$0.actions.contains(.setText) }
                        }))
            case .toggle:
                unsafe WindowsCOM.vtable(
                    IToggleProviderVtbl(
                        QueryInterface: {
                            unsafe WindowsAccessibilityElement.this($0).queryInterface($1, $2)
                        },
                        AddRef: { unsafe WindowsCOM.addRef($0) },
                        Release: {
                            unsafe WindowsCOM.release(UnsafeMutableRawPointer($0))
                        },
                        Toggle: { unsafe WindowsAccessibilityElement.this($0).perform(.press) },
                        get_ToggleState: { this, out in
                            unsafe WindowsAccessibilityElement.this(this).state(
                                UnsafeMutableRawPointer(out)?.assumingMemoryBound(to: Int32.self)
                            ) { $0.state.contains(.checked) ? 1 : 0 }
                        }))
            case .rangeValue:
                unsafe WindowsCOM.vtable(
                    IRangeValueProviderVtbl(
                        QueryInterface: {
                            unsafe WindowsAccessibilityElement.this($0).queryInterface($1, $2)
                        },
                        AddRef: { unsafe WindowsCOM.addRef($0) },
                        Release: {
                            unsafe WindowsCOM.release(UnsafeMutableRawPointer($0))
                        },
                        SetValue: {
                            unsafe WindowsAccessibilityElement.this($0).perform(
                                .setValue, value: $1)
                        },
                        get_Value: {
                            unsafe WindowsAccessibilityElement.this($0).range($1) { $0.current }
                        },
                        get_IsReadOnly: {
                            unsafe WindowsAccessibilityElement.this($0).flag(
                                UnsafeMutableRawPointer($1)
                            ) { !$0.actions.contains(.setValue) }
                        },
                        get_Maximum: {
                            unsafe WindowsAccessibilityElement.this($0).range($1) { $0.maximum }
                        },
                        get_Minimum: {
                            unsafe WindowsAccessibilityElement.this($0).range($1) { $0.minimum }
                        },
                        get_LargeChange: {
                            unsafe WindowsAccessibilityElement.this($0).range($1) {
                                $0.increment ?? 0
                            }
                        },
                        get_SmallChange: {
                            unsafe WindowsAccessibilityElement.this($0).range($1) {
                                $0.increment ?? 0
                            }
                        }))
            case .expandCollapse:
                unsafe WindowsCOM.vtable(
                    IExpandCollapseProviderVtbl(
                        QueryInterface: {
                            unsafe WindowsAccessibilityElement.this($0).queryInterface($1, $2)
                        },
                        AddRef: { unsafe WindowsCOM.addRef($0) },
                        Release: {
                            unsafe WindowsCOM.release(UnsafeMutableRawPointer($0))
                        },
                        Expand: { unsafe WindowsAccessibilityElement.this($0).perform(.expand) },
                        Collapse: {
                            unsafe WindowsAccessibilityElement.this($0).perform(.collapse)
                        },
                        get_ExpandCollapseState: { this, out in
                            unsafe WindowsAccessibilityElement.this(this).state(
                                UnsafeMutableRawPointer(out)?.assumingMemoryBound(to: Int32.self)
                            ) { $0.state.contains(.expanded) ? 1 : 0 }
                        }))
            }
        }
    }
}
#endif
