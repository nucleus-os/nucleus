@MainActor
open class ViewController: Responder, ~Sendable {
    private var loaded = false
    private var storedView: View?
    #if canImport(Observation)
    package var ownedObservationTokens: [ObjectIdentifier: RetainedObservationToken] = [:]
    #endif
    public var representedObject: Any?
    package weak var parentWindow: Window?

    public override init() {
        super.init()
    }

    isolated deinit {
        #if canImport(Observation)
        cancelOwnedObservations()
        #endif
    }

    public convenience init(view: View) {
        self.init()
        setView(view)
    }

    open func loadView() {
        storedView = View()
    }

    open func viewDidLoad() {}
    open func viewWillAppear() {}
    open func viewDidLayout() {}

    public var view: View {
        loadViewIfNeeded()
        return storedView!
    }

    package var rootView: View? {
        storedView
    }

    public func setView(_ view: View) {
        #if canImport(Observation)
        if let storedView, storedView !== view {
            cancelOwnedObservations()
            storedView.cancelOwnedObservations()
        }
        #endif
        storedView?.owningViewController = nil
        storedView = view
        view.owningViewController = self
        loaded = true
    }

    package func clearLoadedView() {
        #if canImport(Observation)
        cancelOwnedObservations()
        #endif
        storedView = nil
        loaded = false
    }

    public func loadViewIfNeeded() {
        guard !loaded else { return }
        loadView()
        storedView?.owningViewController = self
        loaded = true
        viewDidLoad()
    }

    open override var nextResponder: Responder? {
        get { parentWindow ?? explicitNextResponder }
        set { setExplicitNextResponder(newValue) }
    }
}
