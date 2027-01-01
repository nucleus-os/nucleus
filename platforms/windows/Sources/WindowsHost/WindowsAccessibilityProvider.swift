// UI Automation providers for a window's accessibility tree. UI Automation
// calls a server-side provider from any thread, so each provider answers
// from the snapshot the window last published, held under a lock, and
// sends actions to the main actor without waiting for them.
//
// Each provider is one COM object that implements every provider interface
// through the tables `WindowsUI` generates.

#if os(Windows)
import BitmeadowSynchronization
import BitmeadowUI
import WindowsCOM
import WindowsTranslation
import WindowsUI
import WindowsUIC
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
        unsafe WindowsAccessibilityElement(tree: self, id: nil)
            .interface(UIA.rawElementProviderSimpleTable)
            .assumingMemoryBound(to: IRawElementProviderSimple.self)
    }

    /// Tell UI Automation's clients that `id` took focus.
    @MainActor
    func raiseFocus(_ id: AccessibilityID) {
        let provider = unsafe WindowsAccessibilityElement(tree: self, id: id)
            .interface(UIA.rawElementProviderSimpleTable)
            .assumingMemoryBound(to: IRawElementProviderSimple.self)
        _ = unsafe UiaRaiseAutomationEvent(provider, UIA_AutomationFocusChangedEventId)
        _ = unsafe ComIdentity.release(provider)
    }
}

@safe
final class WindowsAccessibilityElement: Sendable,
    UIA.RawElementProviderSimpleImplementation, UIA.RawElementProviderFragmentImplementation,
    UIA.RawElementProviderFragmentRootImplementation, UIA.InvokeProviderImplementation,
    UIA.ValueProviderImplementation, UIA.ToggleProviderImplementation,
    UIA.RangeValueProviderImplementation, UIA.ExpandCollapseProviderImplementation
{
    /// The interfaces an element implements; the first answers `IUnknown`.
    private static let tables = [
        UIA.rawElementProviderSimpleTable, UIA.rawElementProviderFragmentTable,
        UIA.rawElementProviderFragmentRootTable, UIA.invokeProviderTable,
        UIA.valueProviderTable, UIA.toggleProviderTable, UIA.rangeValueProviderTable,
        UIA.expandCollapseProviderTable,
    ]

    let com = ComIdentity(tables)
    private let tree: WindowsAccessibilityTree
    /// The node this element shows; nil for the window's fragment root,
    /// whose node the tree names.
    private let id: AccessibilityID?

    fileprivate init(tree: WindowsAccessibilityTree, id: AccessibilityID?) {
        self.tree = tree
        self.id = id
        com.bind(self)
    }

    /// Only the window's own element is a fragment root.
    func answers(_ table: ComTable) -> Bool {
        table != UIA.rawElementProviderFragmentRootTable || id == nil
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

    /// A fragment interface pointer for `target`, written to `out`.
    private func fragment(
        _ target: AccessibilityID?, root: AccessibilityID,
        _ out: UnsafeMutablePointer<UnsafeMutablePointer<IRawElementProviderFragment>?>
    ) {
        unsafe out.pointee = target.map {
            unsafe element($0, root: root).interface(UIA.rawElementProviderFragmentTable)
                .assumingMemoryBound(to: IRawElementProviderFragment.self)
        }
    }

    private func perform(_ action: AccessibilityAction, text: String? = nil, value: Double? = nil)
        -> HRESULT
    {
        guard let (_, _, node) = resolve() else { return UIA_E_ELEMENTNOTAVAILABLE }
        guard node.state.contains(.enabled) else { return UIA_E_ELEMENTNOTENABLED }
        guard node.actions.contains(action) else { return UIA_E_INVALIDOPERATION }
        tree.perform(
            AccessibilityActionRequest(target: node.id, action: action, text: text, value: value))
        return S_OK
    }

    private func node() -> AccessibilityNodeSnapshot? { resolve()?.node }

    /// Writes what `body` reads of this element's node.
    private func answer<Value>(
        _ out: UnsafeMutablePointer<Value>?, _ body: (AccessibilityNodeSnapshot) -> Value?
    ) -> HRESULT {
        guard let out = unsafe out else { return E_POINTER }
        guard let node = node(), let value = body(node) else { return UIA_E_ELEMENTNOTAVAILABLE }
        unsafe out.pointee = value
        return S_OK
    }

    // MARK: IRawElementProviderSimple

    func get_ProviderOptions(retVal: UnsafeMutablePointer<ProviderOptions>?) -> HRESULT {
        guard let retVal = unsafe retVal else { return E_POINTER }
        unsafe retVal.pointee = ProviderOptions_ServerSideProvider
        return S_OK
    }

    func getPatternProvider(
        patternId: Int32, retVal: UnsafeMutablePointer<UnsafeMutablePointer<IUnknown>?>?
    ) -> HRESULT {
        guard let retVal = unsafe retVal else { return E_POINTER }
        unsafe retVal.pointee = nil
        guard id != nil, let (_, _, node) = resolve(),
            let pattern = WindowsAccessibilityPattern(rawValue: patternId),
            WindowsAccessibility.patterns(node).contains(pattern)
        else { return S_OK }
        let table =
            switch pattern {
            case .invoke: UIA.invokeProviderTable
            case .value: UIA.valueProviderTable
            case .rangeValue: UIA.rangeValueProviderTable
            case .expandCollapse: UIA.expandCollapseProviderTable
            case .toggle: UIA.toggleProviderTable
            }
        unsafe retVal.pointee = interface(table).assumingMemoryBound(to: IUnknown.self)
        return S_OK
    }

    func getPropertyValue(propertyId: Int32, retVal: UnsafeMutablePointer<VARIANT>?) -> HRESULT {
        guard let retVal = unsafe retVal else { return E_POINTER }
        unsafe retVal.pointee = VARIANT()
        guard let (state, _, node) = resolve(),
            let value = WindowsAccessibility.property(
                propertyId, of: node, parent: node.parentID.flatMap { state.snapshot.nodes[$0] })
        else { return S_OK }
        switch value {
        case .int(let value): unsafe retVal.pointee = .integer(value)
        case .bool(let value): unsafe retVal.pointee = .boolean(value)
        case .string(let value):
            guard let variant = unsafe VARIANT.string(value) else { return E_OUTOFMEMORY }
            unsafe retVal.pointee = variant
        }
        return S_OK
    }

    func get_HostRawElementProvider(
        retVal: UnsafeMutablePointer<UnsafeMutablePointer<IRawElementProviderSimple>?>?
    ) -> HRESULT {
        guard let retVal = unsafe retVal else { return E_POINTER }
        unsafe retVal.pointee = nil
        // The fragment root's window supplies what UI Automation knows of
        // every window: its frame, title bar and process.
        guard id == nil else { return S_OK }
        return unsafe UiaHostProviderFromHwnd(tree.window, retVal)
    }

    // MARK: IRawElementProviderFragment

    func navigate(
        direction: NavigateDirection,
        retVal: UnsafeMutablePointer<UnsafeMutablePointer<IRawElementProviderFragment>?>?
    ) -> HRESULT {
        guard let retVal = unsafe retVal else { return E_POINTER }
        unsafe retVal.pointee = nil
        guard
            let direction = WindowsAccessibilityDirection(
                rawValue: Int32(truncatingIfNeeded: direction.rawValue)),
            let (state, root, node) = resolve()
        else { return S_OK }
        let target = WindowsAccessibility.navigate(
            from: node.id, direction, root: root, in: state.snapshot)
        unsafe fragment(target, root: root, retVal)
        return S_OK
    }

    func getRuntimeId(retVal: UnsafeMutablePointer<UnsafeMutablePointer<SAFEARRAY>?>?) -> HRESULT {
        guard let retVal = unsafe retVal else { return E_POINTER }
        unsafe retVal.pointee = nil
        // The fragment root takes its window's runtime ID.
        guard let id else { return S_OK }
        guard let array = unsafe SAFEARRAY.integers(WindowsAccessibility.runtimeID(id)) else {
            return E_OUTOFMEMORY
        }
        unsafe retVal.pointee = array
        return S_OK
    }

    func get_BoundingRectangle(retVal: UnsafeMutablePointer<UiaRect>?) -> HRESULT {
        guard let retVal = unsafe retVal else { return E_POINTER }
        unsafe retVal.pointee = UiaRect(left: 0, top: 0, width: 0, height: 0)
        // The window supplies the fragment root's bounds.
        guard id != nil, let (state, _, node) = resolve() else { return S_OK }
        let rect = WindowsAccessibility.screenRect(
            node.frameInScene, window: state.origin, client: tree.clientOrigin(), scale: state.scale
        )
        unsafe retVal.pointee = UiaRect(
            left: rect.left, top: rect.top, width: rect.width, height: rect.height)
        return S_OK
    }

    func getEmbeddedFragmentRoots(
        retVal: UnsafeMutablePointer<UnsafeMutablePointer<SAFEARRAY>?>?
    ) -> HRESULT {
        unsafe retVal?.pointee = nil
        return S_OK
    }

    func setFocus() -> HRESULT { perform(.focus) }

    func get_FragmentRoot(
        retVal: UnsafeMutablePointer<UnsafeMutablePointer<IRawElementProviderFragmentRoot>?>?
    ) -> HRESULT {
        guard let retVal = unsafe retVal else { return E_POINTER }
        unsafe retVal.pointee = WindowsAccessibilityElement(tree: tree, id: nil)
            .interface(UIA.rawElementProviderFragmentRootTable)
            .assumingMemoryBound(to: IRawElementProviderFragmentRoot.self)
        return S_OK
    }

    // MARK: IRawElementProviderFragmentRoot

    func elementProviderFromPoint(
        x: Double, y: Double,
        retVal: UnsafeMutablePointer<UnsafeMutablePointer<IRawElementProviderFragment>?>?
    ) -> HRESULT {
        guard let retVal = unsafe retVal else { return E_POINTER }
        unsafe retVal.pointee = nil
        guard let (state, root, _) = resolve() else { return S_OK }
        let point = WindowsAccessibility.scenePoint(
            x: x, y: y, window: state.origin, client: tree.clientOrigin(), scale: state.scale)
        let target = WindowsAccessibility.element(at: point, root: root, in: state.snapshot) ?? root
        unsafe fragment(target, root: root, retVal)
        return S_OK
    }

    func getFocus(
        retVal: UnsafeMutablePointer<UnsafeMutablePointer<IRawElementProviderFragment>?>?
    ) -> HRESULT {
        guard let retVal = unsafe retVal else { return E_POINTER }
        unsafe retVal.pointee = nil
        guard let (state, root, _) = resolve() else { return S_OK }
        unsafe fragment(
            WindowsAccessibility.focus(root: root, in: state.snapshot), root: root, retVal)
        return S_OK
    }

    // MARK: Patterns

    func invoke() -> HRESULT { perform(.press) }

    func valueProvider_SetValue(val: PCWSTR?) -> HRESULT {
        guard let val = unsafe val else { return E_POINTER }
        return perform(.setText, text: unsafe String(decodingCString: val, as: UTF16.self))
    }

    func valueProvider_get_Value(retVal: UnsafeMutablePointer<BSTR?>?) -> HRESULT {
        guard let retVal = unsafe retVal else { return E_POINTER }
        guard let node = node() else { return UIA_E_ELEMENTNOTAVAILABLE }
        unsafe retVal.pointee = (node.value ?? "").withCString(encodedAs: UTF16.self) {
            unsafe SysAllocString($0)
        }
        return unsafe retVal.pointee == nil ? E_OUTOFMEMORY : S_OK
    }

    func valueProvider_get_IsReadOnly(retVal: UnsafeMutablePointer<Int32>?) -> HRESULT {
        unsafe answer(retVal) { $0.actions.contains(.setText) ? 0 : 1 }
    }

    func toggle() -> HRESULT { perform(.press) }

    func get_ToggleState(retVal: UnsafeMutablePointer<ToggleState>?) -> HRESULT {
        unsafe answer(retVal) { $0.state.contains(.checked) ? ToggleState_On : ToggleState_Off }
    }

    func rangeValueProvider_SetValue(val: Double) -> HRESULT { perform(.setValue, value: val) }

    func rangeValueProvider_get_Value(retVal: UnsafeMutablePointer<Double>?) -> HRESULT {
        unsafe answer(retVal) { $0.rangeValue?.current }
    }

    func rangeValueProvider_get_IsReadOnly(retVal: UnsafeMutablePointer<Int32>?) -> HRESULT {
        unsafe answer(retVal) { $0.actions.contains(.setValue) ? 0 : 1 }
    }

    func get_Maximum(retVal: UnsafeMutablePointer<Double>?) -> HRESULT {
        unsafe answer(retVal) { $0.rangeValue?.maximum }
    }

    func get_Minimum(retVal: UnsafeMutablePointer<Double>?) -> HRESULT {
        unsafe answer(retVal) { $0.rangeValue?.minimum }
    }

    func get_LargeChange(retVal: UnsafeMutablePointer<Double>?) -> HRESULT {
        unsafe answer(retVal) { $0.rangeValue.map { $0.increment ?? 0 } }
    }

    func get_SmallChange(retVal: UnsafeMutablePointer<Double>?) -> HRESULT {
        unsafe answer(retVal) { $0.rangeValue.map { $0.increment ?? 0 } }
    }

    func expand() -> HRESULT { perform(.expand) }

    func collapse() -> HRESULT { perform(.collapse) }

    func get_ExpandCollapseState(retVal: UnsafeMutablePointer<ExpandCollapseState>?) -> HRESULT {
        unsafe answer(retVal) {
            $0.state.contains(.expanded)
                ? ExpandCollapseState_Expanded : ExpandCollapseState_Collapsed
        }
    }
}
#endif
