import CxxStdlib
import NucleusReactRuntimeCxxBridge
package import NucleusUI
import NucleusUIEmbedder
import Synchronization
import Tracy

// Swift-native snapshots of `nucleus::react::MountMutation`. The raw C++ value
// never appears in cross-module Swift API. A tagged event retains only the data
// its mutation uses, and component classification happens once while the C++
// snapshot is still borrowed.
package enum MountComponentKind: Sendable {
    case root
    case view
    case text
    case image
    case scrollView
    case other

    init(_ kind: nucleus.react.MountComponentKind) {
        switch kind {
        case .Root:
            self = .root
        case .View:
            self = .view
        case .Text:
            self = .text
        case .Image:
            self = .image
        case .ScrollView:
            self = .scrollView
        case .Other:
            self = .other
        @unknown default:
            self = .other
        }
    }

    var isCreatable: Bool {
        self == .view || self == .text || self == .image || self == .scrollView
    }
}

package struct MountViewSnapshot: Sendable {
    package let nativeID: String
    package let frame: Rect
    /// The resolved view props; absent for the root, whose view the host owns.
    package let style: MountViewStyle?

    package init(nativeID: String, frame: Rect, style: MountViewStyle? = nil) {
        self.nativeID = nativeID
        self.frame = frame
        self.style = style
    }
}

/// A mounted view's resolved `ViewProps`, translated once in C++ from Fabric's
/// props and applied to its NucleusUI view by the mount and by Reanimated's
/// synchronous updates alike.
package struct MountViewStyle: Sendable, Equatable {
    package var opacity: Double
    package var transform: Transform
    package var backgroundColor: Color?
    package var cornerRadius: CornerRadius
    package var border: Border
    package var clipsToBounds: Bool
    package var shadow: Shadow
    package var pointerEvents: ReactPointerEvents
    package var hitSlop: EdgeInsets
    package var backfaceHidden: Bool
    package var cursor: Cursor?

    /// The props of a view React Native has not styled, which are a fresh
    /// NucleusUI view's own.
    package init(
        opacity: Double = 1,
        transform: Transform = .identity,
        backgroundColor: Color? = nil,
        cornerRadius: CornerRadius = .zero,
        border: Border = .none,
        clipsToBounds: Bool = false,
        shadow: Shadow = .none,
        pointerEvents: ReactPointerEvents = .auto,
        hitSlop: EdgeInsets = .zero,
        backfaceHidden: Bool = false,
        cursor: Cursor? = nil
    ) {
        self.opacity = opacity
        self.transform = transform
        self.backgroundColor = backgroundColor
        self.cornerRadius = cornerRadius
        self.border = border
        self.clipsToBounds = clipsToBounds
        self.shadow = shadow
        self.pointerEvents = pointerEvents
        self.hitSlop = hitSlop
        self.backfaceHidden = backfaceHidden
        self.cursor = cursor
    }

    /// Whether the view shows its back to the viewer and asked to hide it: its
    /// transform turns the plane's normal away.
    var hidesBackface: Bool {
        backfaceHidden && transform.m22 < 0
    }
}

package enum MountComponentSnapshot: Sendable {
    case root(MountViewSnapshot)
    case view(MountViewSnapshot)
    case text(
        MountViewSnapshot,
        text: String,
        attributes: TextAttributesSnapshot?)
    case image(
        MountViewSnapshot,
        source: String?)
    case scrollView(MountViewSnapshot, ReactScrollViewProps)
    case other

    package var kind: MountComponentKind {
        switch self {
        case .root: .root
        case .view: .view
        case .text: .text
        case .image: .image
        case .scrollView: .scrollView
        case .other: .other
        }
    }

    var viewSnapshot: MountViewSnapshot? {
        switch self {
        case .root(let snapshot),
            .view(let snapshot),
            .text(let snapshot, _, _),
            .image(let snapshot, _),
            .scrollView(let snapshot, _):
            snapshot
        case .other:
            nil
        }
    }

    fileprivate var copiedBytes: MountCopiedBytes {
        var result = MountCopiedBytes()
        if let viewSnapshot {
            result.nativeID = UInt64(viewSnapshot.nativeID.utf8.count)
        }
        switch self {
        case .text(_, let text, _):
            result.text = UInt64(text.utf8.count)
        case .image(_, let source):
            result.image = UInt64(source?.utf8.count ?? 0)
        case .root, .view, .scrollView, .other:
            break
        }
        return result
    }
}

package enum MountEvent: Sendable {
    case create(
        surfaceID: Int,
        tag: Int,
        componentName: String?,
        component: MountComponentSnapshot)
    case delete(surfaceID: Int, tag: Int)
    case insert(
        surfaceID: Int,
        parentTag: Int,
        childTag: Int,
        index: Int)
    case remove(surfaceID: Int, childTag: Int)
    case update(
        surfaceID: Int,
        tag: Int,
        component: MountComponentSnapshot)
    /// A command React dispatched to the view `tag` names, with its arguments
    /// as a JSON array.
    case command(
        surfaceID: Int,
        tag: Int,
        name: String,
        argumentsJSON: String)

    package init(_ mutation: borrowing nucleus.react.MountMutation) {
        let surfaceID = Int(mutation.surfaceId)
        switch mutation.type {
        case .Create:
            let kind = MountComponentKind(
                mutation.componentKind)
            let componentName = String(mutation.componentName)
            self = .create(
                surfaceID: surfaceID,
                tag: Int(mutation.tag),
                componentName: kind.isCreatable ? componentName : nil,
                component: MountComponentSnapshot(
                    mutation, kind: kind))
        case .Delete:
            self = .delete(
                surfaceID: surfaceID,
                tag: Int(mutation.oldTag))
        case .Insert:
            self = .insert(
                surfaceID: surfaceID,
                parentTag: Int(mutation.parentTag),
                childTag: Int(mutation.newTag),
                index: Int(mutation.index))
        case .Remove:
            self = .remove(
                surfaceID: surfaceID,
                childTag: Int(mutation.oldTag))
        case .Update:
            self = .update(
                surfaceID: surfaceID,
                tag: Int(mutation.newTag),
                component: MountComponentSnapshot(
                    mutation,
                    kind: MountComponentKind(
                        mutation.componentKind)))
        @unknown default:
            self = .update(
                surfaceID: surfaceID,
                tag: Int(mutation.newTag),
                component: .other)
        }
    }

    package var surfaceID: Int {
        switch self {
        case .create(let surfaceID, _, _, _),
            .delete(let surfaceID, _),
            .insert(let surfaceID, _, _, _),
            .remove(let surfaceID, _),
            .update(let surfaceID, _, _),
            .command(let surfaceID, _, _, _):
            surfaceID
        }
    }

    fileprivate var copiedBytes: MountCopiedBytes {
        switch self {
        case .create(_, _, let componentName, let component):
            var result = component.copiedBytes
            result.componentName =
                UInt64(componentName?.utf8.count ?? 0)
            return result
        case .update(_, _, let component):
            return component.copiedBytes
        case .delete, .insert, .remove, .command:
            return MountCopiedBytes()
        }
    }
}

extension MountComponentSnapshot {
    fileprivate init(
        _ mutation: borrowing nucleus.react.MountMutation,
        kind: MountComponentKind
    ) {
        guard kind != .other else {
            self = .other
            return
        }
        let view = MountViewSnapshot(
            nativeID: mutation.swiftNativeID,
            frame: mutation.swiftFrame,
            style: mutation.style.value.map(MountViewStyle.init))
        switch kind {
        case .root:
            self = .root(view)
        case .view:
            self = .view(view)
        case .text:
            self = .text(
                view,
                text: mutation.swiftText,
                attributes: mutation.textAttributes.value.map(
                    TextAttributesSnapshot.init))
        case .image:
            self = .image(
                view,
                source: mutation.swiftImageSource)
        case .scrollView:
            self = .scrollView(
                view,
                mutation.scrollView.value.map(ReactScrollViewProps.init) ?? ReactScrollViewProps())
        case .other:
            self = .other
        }
    }
}

extension MountViewStyle {
    init(_ style: nucleus.react.ViewStyle) {
        let m = style.transform
        let cornerRadius = CornerRadius(
            topLeft: style.radiusTopLeft,
            topRight: style.radiusTopRight,
            bottomRight: style.radiusBottomRight,
            bottomLeft: style.radiusBottomLeft)
        self.init(
            opacity: style.opacity,
            transform: Transform(
                m00: m.m11, m01: m.m12, m02: m.m13, m03: m.m14,
                m10: m.m21, m11: m.m22, m12: m.m23, m13: m.m24,
                m20: m.m31, m21: m.m32, m22: m.m33, m23: m.m34,
                m30: m.m41, m31: m.m42, m32: m.m43, m33: m.m44),
            backgroundColor: style.backgroundColor.value.map(Color.init(react:)),
            cornerRadius: cornerRadius,
            border: Border(
                top: .init(
                    width: style.borderTop.width, color: Color(react: style.borderTop.color)),
                right: .init(
                    width: style.borderRight.width, color: Color(react: style.borderRight.color)),
                bottom: .init(
                    width: style.borderBottom.width, color: Color(react: style.borderBottom.color)),
                left: .init(
                    width: style.borderLeft.width, color: Color(react: style.borderLeft.color))),
            clipsToBounds: style.clipsToBounds,
            shadow: style.shadow.value.map {
                Shadow(
                    offsetX: $0.offsetX,
                    offsetY: $0.offsetY,
                    blurRadius: $0.blurRadius,
                    cornerRadius: cornerRadius.largest,
                    opacity: Double($0.color.alpha),
                    color: Color($0.color.red, $0.color.green, $0.color.blue, 1))
            } ?? .none,
            pointerEvents: ReactPointerEvents(style.pointerEvents),
            hitSlop: EdgeInsets(
                top: style.hitSlop.top,
                left: style.hitSlop.left,
                bottom: style.hitSlop.bottom,
                right: style.hitSlop.right),
            backfaceHidden: style.backfaceHidden,
            cursor: Cursor(react: style.cursor))
    }
}

extension Color {
    fileprivate init(react color: nucleus.react.Color) {
        self.init(color.red, color.green, color.blue, color.alpha)
    }
}

extension ReactPointerEvents {
    fileprivate init(_ value: nucleus.react.PointerEvents) {
        switch value {
        case .Auto: self = .auto
        case .None: self = .none
        case .BoxNone: self = .boxNone
        case .BoxOnly: self = .boxOnly
        @unknown default: self = .auto
        }
    }
}

extension Cursor {
    /// `nil` for `auto`, which inherits the cursor of the view beneath.
    fileprivate init?(react cursor: nucleus.react.Cursor) {
        switch cursor {
        case .Auto: return nil
        case .Arrow: self = .arrow
        case .PointingHand: self = .pointingHand
        case .Text: self = .text
        case .Crosshair: self = .crosshair
        case .NotAllowed: self = .notAllowed
        case .Grab: self = .grab
        case .Grabbing: self = .grabbing
        case .ResizeLeftRight: self = .resizeLeftRight
        case .ResizeUpDown: self = .resizeUpDown
        case .ResizeNorthWestSouthEast: self = .resizeNorthWestSouthEast
        case .ResizeNorthEastSouthWest: self = .resizeNorthEastSouthWest
        case .Wait: self = .wait
        case .Help: self = .help
        @unknown default: return nil
        }
    }
}

// Swift-native snapshot of `nucleus::react::TextAttributes`. Same
// rationale as `MountEvent` — the raw C++ struct doesn't surface in
// cross-module Swift API signatures.
package enum MountTextAlignment: Sendable { case natural, leading, center, trailing }
package enum MountLineBreakMode: Sendable { case clipping, truncatingTail, wordWrapping }

package struct TextAttributesSnapshot: Sendable {
    package let fontFamily: String
    package let fontSize: Float
    package let fontWeight: Int
    package let fontSlant: Int
    package let textColor: MountEventColor?
    package let lineHeight: Double
    package let alignment: MountTextAlignment
    package let maximumNumberOfLines: Int
    package let lineBreakMode: MountLineBreakMode

    package init(
        fontFamily: String,
        fontSize: Float,
        fontWeight: Int,
        fontSlant: Int,
        textColor: MountEventColor?,
        lineHeight: Double,
        alignment: MountTextAlignment,
        maximumNumberOfLines: Int,
        lineBreakMode: MountLineBreakMode
    ) {
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.fontWeight = fontWeight
        self.fontSlant = fontSlant
        self.textColor = textColor
        self.lineHeight = lineHeight
        self.alignment = alignment
        self.maximumNumberOfLines = maximumNumberOfLines
        self.lineBreakMode = lineBreakMode
    }

    init(_ attributes: nucleus.react.TextAttributes) {
        let alignment: MountTextAlignment
        switch attributes.alignment {
        case .Natural: alignment = .natural
        case .Leading: alignment = .leading
        case .Center: alignment = .center
        case .Trailing: alignment = .trailing
        @unknown default: alignment = .natural
        }
        let lineBreakMode: MountLineBreakMode
        switch attributes.lineBreakMode {
        case .Clipping: lineBreakMode = .clipping
        case .TruncatingTail: lineBreakMode = .truncatingTail
        case .WordWrapping: lineBreakMode = .wordWrapping
        @unknown default: lineBreakMode = .clipping
        }
        self.init(
            fontFamily: String(attributes.fontFamily),
            fontSize: attributes.fontSize,
            fontWeight: Int(attributes.fontWeight),
            fontSlant: Int(attributes.fontSlant),
            textColor: attributes.textColor.value.map {
                MountEventColor(
                    red: $0.red,
                    green: $0.green,
                    blue: $0.blue,
                    alpha: $0.alpha)
            },
            lineHeight: attributes.lineHeight,
            alignment: alignment,
            maximumNumberOfLines:
                Int(attributes.maximumNumberOfLines),
            lineBreakMode: lineBreakMode)
    }
}

// Per-surface materializer state. `registerContext` installs the context
// before the consumer applies events for that surface; the consumer routes
// incoming `didFinishTransaction` batches to its registry and root view.
@MainActor
package final class MountSurfaceContext {
    package let surfaceID: Int
    /// The surface's root component view, which its host places in a scene.
    package let rootView: ReactRootView
    package let registry: ViewComponentViewRegistry
    /// The environment every component view of the surface lays out in;
    /// `updateEnvironment` changes it.
    package private(set) var environment: ReactSurfaceEnvironment
    package var onMaterialize: ((ViewComponentViewRegistry) -> Void)?
    /// Hit-tests input on the surface's views and sends it to `inputSink`.
    package let touchHandler: ReactSurfaceTouchHandler

    package init(
        surfaceID: Int,
        registry: ViewComponentViewRegistry,
        environment: ReactSurfaceEnvironment,
        inputSink: (any ReactSurfaceInputSink)? = nil
    ) {
        self.surfaceID = surfaceID
        self.registry = registry
        self.environment = environment
        let rootView = ReactRootView(reactTag: surfaceID)
        let touchHandler = ReactSurfaceTouchHandler(surfaceID: surfaceID, sink: inputSink)
        rootView.touchHandler = touchHandler
        touchHandler.rootView = rootView
        self.rootView = rootView
        self.touchHandler = touchHandler
    }

    /// Applies `environment` to every component view of the surface, and to
    /// the ones it creates from now on.
    package func updateEnvironment(_ environment: ReactSurfaceEnvironment) {
        guard environment != self.environment else { return }
        self.environment = environment
        for component in registry.components {
            component.updateEnvironment(environment)
        }
    }
}

// Unified Fabric mount consumer. The bridge buffers each mutation through `didMount`, and on
// `didFinishTransaction(surfaceID:)` the consumer materializes the
// batch against the registered surface context. Events that arrive
// after host surface registration but before a materializer context is
// registered stay buffered; `registerContext` immediately flushes whatever
// has accumulated.
private struct MountCopiedBytes: Sendable {
    var componentName: UInt64 = 0
    var text: UInt64 = 0
    var nativeID: UInt64 = 0
    var image: UInt64 = 0
}

package struct MountDrainMetrics: Sendable, Equatable {
    package var completedBatchesQueued: UInt64 = 0
    package var drainTasksScheduled: UInt64 = 0
    package var batchesDrained: UInt64 = 0
    package var mutationsMaterialized: UInt64 = 0
    package var staleBatchesRejected: UInt64 = 0
    package var staleMutationsRejected: UInt64 = 0
    package var pureRemovalBatches: UInt64 = 0
    package var bulkRemovalGroups: UInt64 = 0
    package var bulkRemovedChildren: UInt64 = 0
    package var copiedComponentNameBytes: UInt64 = 0
    package var copiedTextBytes: UInt64 = 0
    package var copiedNativeIDBytes: UInt64 = 0
    package var copiedImageBytes: UInt64 = 0
    package var lastBatchesDrainedPerTask: UInt64 = 0
}

package struct MountBookkeepingCounts: Sendable, Equatable {
    package var queuedBatches: Int
    package var generations: Int
    package var retiredSurfaces: Int
    package var inFlightSurfaces: Int

    package init(
        queuedBatches: Int,
        generations: Int,
        retiredSurfaces: Int,
        inFlightSurfaces: Int
    ) {
        self.queuedBatches = queuedBatches
        self.generations = generations
        self.retiredSurfaces = retiredSurfaces
        self.inFlightSurfaces = inFlightSurfaces
    }
}

package typealias MountDrainOperation = @MainActor @Sendable () -> Void
package typealias MountDrainScheduler =
    @Sendable (@escaping MountDrainOperation) -> Void

package final class MountConsumer: Sendable {
    private struct IncomingState: Sendable {
        var pending: [Int: [MountEvent]] = [:]
        var completedBatches: [CompletedBatch] = []
        var completedHead: Int = 0
        var drainScheduled = false
        var generations: [Int: UInt64] = [:]
        var activeSurfaces: Set<Int> = []
        var retiredSurfaces: Set<Int> = []
        var inFlightBatchCounts: [Int: Int] = [:]
        var metrics = MountDrainMetrics()
    }

    private struct CompletedBatch: Sendable {
        let surfaceID: Int
        let generation: UInt64
        let events: [MountEvent]
    }

    private let incoming = Mutex(IncomingState())
    private let scheduleDrain: MountDrainScheduler
    @MainActor private var pendingBySurface: [Int: [MountEvent]] = [:]
    @MainActor
    private var contextsBySurface: [Int: MountSurfaceContext] = [:]

    package convenience init() {
        self.init(scheduleDrain: { operation in
            Task { @MainActor in
                operation()
            }
        })
    }

    package init(scheduleDrain: @escaping MountDrainScheduler) {
        self.scheduleDrain = scheduleDrain
    }

    package func didMount(_ mutation: borrowing nucleus.react.MountMutation) {
        enqueue(MountEvent(mutation))
    }

    package func didFinishTransaction(surfaceID: Int32) {
        let id = Int(surfaceID)
        completeBatch(surfaceID: id) { state in
            state.pending.removeValue(forKey: id) ?? []
        }
    }

    /// Queues a command after every transaction already finished, so it
    /// reaches the views they mount, as React Native's iOS mounting manager
    /// orders commands after pending mounts.
    package func didDispatchCommand(
        surfaceID: Int32,
        tag: Int32,
        name: String,
        argumentsJSON: String
    ) {
        let id = Int(surfaceID)
        let command = MountEvent.command(
            surfaceID: id, tag: Int(tag), name: name, argumentsJSON: argumentsJSON)
        completeBatch(surfaceID: id) { _ in [command] }
    }

    private func completeBatch(
        surfaceID id: Int,
        events: (inout IncomingState) -> [MountEvent]
    ) {
        let shouldSchedule = incoming.withLock { state in
            guard state.activeSurfaces.contains(id) else {
                state.pending.removeValue(forKey: id)
                state.metrics.staleBatchesRejected &+= 1
                return false
            }
            let batch = CompletedBatch(
                surfaceID: id,
                generation: state.generations[id, default: 0],
                events: events(&state)
            )
            state.completedBatches.append(batch)
            state.inFlightBatchCounts[id, default: 0] += 1
            state.metrics.completedBatchesQueued &+= 1
            guard !state.drainScheduled else { return false }
            state.drainScheduled = true
            state.metrics.drainTasksScheduled &+= 1
            return true
        }
        traceIncomingMetrics()
        guard shouldSchedule else { return }
        scheduleDrain { @MainActor [self] in
            drainCompletedBatches()
        }
    }

    package func enqueue(_ event: MountEvent) {
        incoming.withLock { state in
            guard
                state.activeSurfaces.contains(event.surfaceID),
                !state.retiredSurfaces.contains(event.surfaceID)
            else {
                state.metrics.staleMutationsRejected &+= 1
                return
            }
            state.pending[event.surfaceID, default: []].append(event)
            let copied = event.copiedBytes
            state.metrics.copiedComponentNameBytes &+=
                copied.componentName
            state.metrics.copiedTextBytes &+= copied.text
            state.metrics.copiedNativeIDBytes &+= copied.nativeID
            state.metrics.copiedImageBytes &+= copied.image
        }
        traceIncomingMetrics()
    }

    // MARK: Materializer context lifecycle

    @MainActor
    package func registerSurface(surfaceID: Int) {
        incoming.withLock {
            $0.activeSurfaces.insert(surfaceID)
            $0.retiredSurfaces.remove(surfaceID)
        }
    }

    @MainActor
    package func registerContext(_ context: MountSurfaceContext) {
        registerSurface(surfaceID: context.surfaceID)
        contextsBySurface[context.surfaceID] = context
        flush(surfaceID: context.surfaceID)
    }

    @MainActor
    package func unregisterContext(surfaceID: Int) {
        incoming.withLock {
            $0.activeSurfaces.remove(surfaceID)
            $0.generations[surfaceID, default: 0] &+= 1
            $0.retiredSurfaces.insert(surfaceID)
            $0.pending.removeValue(forKey: surfaceID)
            Self.reclaimRetiredSurfaceIfIdle(
                surfaceID, state: &$0)
        }
        contextsBySurface.removeValue(forKey: surfaceID)
        pendingBySurface.removeValue(forKey: surfaceID)
    }

    @MainActor
    package func context(surfaceID: Int) -> MountSurfaceContext? {
        contextsBySurface[surfaceID]
    }

    @MainActor
    package func pendingCount(surfaceID: Int) -> UInt32 {
        UInt32(pendingBySurface[surfaceID]?.count ?? 0)
    }

    @MainActor
    package func pendingEvents(surfaceID: Int) -> [MountEvent] {
        pendingBySurface[surfaceID] ?? []
    }

    package func metricsSnapshot() -> MountDrainMetrics {
        incoming.withLock { $0.metrics }
    }

    package func bookkeepingCounts() -> MountBookkeepingCounts {
        incoming.withLock {
            MountBookkeepingCounts(
                queuedBatches:
                    $0.completedBatches.count
                    - $0.completedHead,
                generations: $0.generations.count,
                retiredSurfaces:
                    $0.retiredSurfaces.count,
                inFlightSurfaces:
                    $0.inFlightBatchCounts.count)
        }
    }

    package func queuedBatchSurfaceIDs() -> [Int] {
        incoming.withLock {
            guard $0.completedHead < $0.completedBatches.count
            else { return [] }
            return $0.completedBatches[$0.completedHead...]
                .map(\.surfaceID)
        }
    }

    // MARK: Internal flush

    @MainActor
    private func flush(surfaceID: Int) {
        guard let context = contextsBySurface[surfaceID] else {
            // No materializer registered yet; events stay buffered for the
            // next context registration.
            return
        }
        let events = pendingBySurface.removeValue(forKey: surfaceID) ?? []
        let registry = context.registry
        if registry.component(for: context.surfaceID) == nil {
            registry.register(
                ReactComponentViewFactory.root(tag: context.surfaceID, view: context.rootView)
            )
        }
        Trace.plot("swift.rn.mounting.events", UInt64(events.count))
        // A drain runs from a main-actor hop the JavaScript thread scheduled,
        // outside any construction scope; the views it creates belong to the
        // context of the surface's root.
        context.rootView.uiContext.construct {
            materialize(events, in: context)
        }
        context.onMaterialize?(registry)
    }

    @MainActor
    private func materialize(_ events: [MountEvent], in context: MountSurfaceContext) {
        let registry = context.registry
        Trace.zone("rn.mounting.materialize", color: Trace.Color.yellow) {
            if let removal = applyPureRemovalBatch(events, to: registry) {
                incoming.withLock {
                    $0.metrics.pureRemovalBatches &+= 1
                    $0.metrics.bulkRemovalGroups &+= removal.groups
                    $0.metrics.bulkRemovedChildren &+= removal.children
                }
            } else {
                for event in events {
                    apply(event, in: context)
                }
            }
        }
    }

    /// Fabric teardown transactions contain only remove/delete mutations. Their
    /// relative order has no observable intermediate state, so detach each
    /// parent's children in one linear pass instead of repeatedly shifting the
    /// same sibling array from the front.
    @MainActor
    private func applyPureRemovalBatch(
        _ events: [MountEvent],
        to registry: ViewComponentViewRegistry
    ) -> (groups: UInt64, children: UInt64)? {
        struct RemovalGroup {
            var parent: View
            var children: [View]
        }

        guard !events.isEmpty,
            events.allSatisfy({ event in
                switch event {
                case .remove, .delete: true
                default: false
                }
            })
        else { return nil }

        var groupIndices: [ObjectIdentifier: Int] = [:]
        var removalGroups: [RemovalGroup] = []
        for event in events {
            guard case .remove(_, let childTag) = event,
                let child = registry.component(for: childTag)?.view,
                let parent = child.superview
            else { continue }
            let key = ObjectIdentifier(parent)
            if let index = groupIndices[key] {
                removalGroups[index].children.append(child)
            } else {
                groupIndices[key] = removalGroups.count
                removalGroups.append(
                    RemovalGroup(parent: parent, children: [child]))
            }
        }
        for group in removalGroups {
            group.parent.removeSubviews(group.children)
        }
        for event in events {
            if case .delete(_, let tag) = event {
                registry.unregister(tag: tag)
            }
        }
        return (
            groups: UInt64(removalGroups.count),
            children: removalGroups.reduce(into: 0) {
                $0 += UInt64($1.children.count)
            }
        )
    }

    @MainActor
    private func drainCompletedBatches() {
        var drainedThisTask: UInt64 = 0
        while true {
            let next = incoming.withLock {
                state -> (CompletedBatch, Bool)? in
                guard
                    state.completedHead
                        < state.completedBatches.count
                else {
                    state.completedBatches.removeAll(
                        keepingCapacity: true)
                    state.completedHead = 0
                    state.drainScheduled = false
                    state.metrics
                        .lastBatchesDrainedPerTask =
                        drainedThisTask
                    return nil
                }
                let batch =
                    state.completedBatches[
                        state.completedHead]
                state.completedHead += 1
                let current =
                    !state.retiredSurfaces.contains(
                        batch.surfaceID)
                    && state.generations[
                        batch.surfaceID,
                        default: 0] == batch.generation
                return (batch, current)
            }
            guard let (batch, isCurrent) = next else {
                Trace.plot(
                    "swift.rn.mounting.batches_per_drain",
                    drainedThisTask)
                traceIncomingMetrics()
                return
            }
            if isCurrent {
                pendingBySurface[
                    batch.surfaceID,
                    default: []
                ].append(contentsOf: batch.events)
                flush(surfaceID: batch.surfaceID)
            }
            drainedThisTask &+= 1
            incoming.withLock { state in
                state.metrics.batchesDrained &+= 1
                if isCurrent {
                    state.metrics
                        .mutationsMaterialized &+=
                        UInt64(batch.events.count)
                } else {
                    state.metrics
                        .staleBatchesRejected &+= 1
                }
                if let count = state.inFlightBatchCounts[
                    batch.surfaceID]
                {
                    if count <= 1 {
                        state.inFlightBatchCounts.removeValue(
                            forKey: batch.surfaceID)
                    } else {
                        state.inFlightBatchCounts[
                            batch.surfaceID] = count - 1
                    }
                }
                Self.reclaimRetiredSurfaceIfIdle(
                    batch.surfaceID,
                    state: &state)
            }
        }
    }

    private static func reclaimRetiredSurfaceIfIdle(
        _ surfaceID: Int,
        state: inout IncomingState
    ) {
        guard
            !state.activeSurfaces.contains(surfaceID),
            state.retiredSurfaces.contains(surfaceID),
            state.inFlightBatchCounts[surfaceID] == nil,
            state.pending[surfaceID] == nil
        else { return }
        state.retiredSurfaces.remove(surfaceID)
        state.generations.removeValue(forKey: surfaceID)
    }

    private func traceIncomingMetrics() {
        let metrics = metricsSnapshot()
        Trace.plot(
            "swift.rn.mounting.completed_batches_queued",
            metrics.completedBatchesQueued)
        Trace.plot(
            "swift.rn.mounting.drain_tasks_scheduled",
            metrics.drainTasksScheduled)
        Trace.plot(
            "swift.rn.mounting.batches_drained",
            metrics.batchesDrained)
        Trace.plot(
            "swift.rn.mounting.mutations_materialized",
            metrics.mutationsMaterialized)
        Trace.plot(
            "swift.rn.mounting.stale_batches_rejected",
            metrics.staleBatchesRejected)
        Trace.plot(
            "swift.rn.mounting.stale_mutations_rejected",
            metrics.staleMutationsRejected)
        Trace.plot(
            "swift.rn.mounting.pure_removal_batches",
            metrics.pureRemovalBatches)
        Trace.plot(
            "swift.rn.mounting.bulk_removed_children",
            metrics.bulkRemovedChildren)
        Trace.plot(
            "swift.rn.mounting.copied_text_bytes",
            metrics.copiedTextBytes)
        Trace.plot(
            "swift.rn.mounting.copied_native_id_bytes",
            metrics.copiedNativeIDBytes)
        Trace.plot(
            "swift.rn.mounting.copied_image_bytes",
            metrics.copiedImageBytes)
    }

    @MainActor
    private func apply(_ event: MountEvent, in context: MountSurfaceContext) {
        let registry = context.registry
        switch event {
        case .create(
            _, let tag, let componentName,
            let snapshot):
            guard
                snapshot.kind.isCreatable,
                let componentName
            else { return }
            let component = ReactComponentViewFactory.make(
                tag: tag,
                componentName: componentName,
                snapshot: snapshot,
                touchHandler: context.touchHandler)
            component.updateEnvironment(context.environment)
            component.apply(snapshot)
            registry.register(component)
        case .insert(
            _, let parentTag, let childTag, let index):
            guard
                let child = registry.component(for: childTag),
                let parent = registry.component(for: parentTag)
            else {
                return
            }
            parent.mountChild(child.view, at: index)
        case .update(_, let tag, let snapshot):
            if let child = registry.component(for: tag),
                snapshot.kind != .other
            {
                child.apply(snapshot)
            }
        case .remove(_, let childTag):
            if let child = registry.component(for: childTag) {
                child.view.removeFromSuperview()
            }
        case .delete(_, let tag):
            registry.unregister(tag: tag)
        case .command(_, let tag, let name, let argumentsJSON):
            registry.component(for: tag)?.receiveCommand(
                name, arguments: ReactCommandArguments(json: argumentsJSON))
        }
    }
}

package struct MountEventColor: Sendable, Equatable {
    package var red: Float
    package var green: Float
    package var blue: Float
    package var alpha: Float

    package init(red: Float, green: Float, blue: Float, alpha: Float) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }
}

extension nucleus.react.MountMutation {
    fileprivate var swiftFrame: Rect {
        Rect(x: frame.x, y: frame.y, width: frame.width, height: frame.height)
    }

    fileprivate var swiftNativeID: String {
        guard let id = nativeId.value else { return "" }
        return String(id)
    }

    fileprivate var swiftText: String {
        guard let value = text.value else { return "" }
        return String(value)
    }

    fileprivate var swiftImageSource: String? {
        guard let value = imageSource.value else { return nil }
        let resolved = String(value)
        return resolved.isEmpty ? nil : resolved
    }

}

@MainActor
package final class ViewComponentViewRegistry {
    private var componentsByTag: [Int: any ReactComponentView] = [:]

    package init() {}

    package var components: [any ReactComponentView] {
        componentsByTag.values.sorted { $0.tag < $1.tag }
    }

    package func component(for tag: Int) -> (any ReactComponentView)? {
        componentsByTag[tag]
    }

    func register(_ componentView: any ReactComponentView) {
        componentsByTag[componentView.tag] = componentView
    }

    func unregister(tag: Int) {
        componentsByTag.removeValue(forKey: tag)
    }
}

@MainActor
package struct ReactSurfaceEnvironment: Sendable, Equatable {
    package var backingScaleFactor: BackingScaleFactor

    package init(
        backingScaleFactor: BackingScaleFactor = .one
    ) {
        self.backingScaleFactor = backingScaleFactor
    }
}

@MainActor
package protocol ReactComponentView: AnyObject {
    var tag: Int { get }
    var componentName: String { get }
    var nativeID: String { get }
    var view: View { get }

    func apply(_ snapshot: MountComponentSnapshot)
    func updateEnvironment(_ environment: ReactSurfaceEnvironment)
    /// Places a child component's view at `index` among the views this
    /// component's children mount into.
    func mountChild(_ child: View, at index: Int)
    /// Runs a command React dispatched to this view, such as `scrollTo`.
    func receiveCommand(_ name: String, arguments: ReactCommandArguments)
}

@MainActor
package class ReactBaseComponentView: ReactComponentView {
    package let tag: Int
    package let componentName: String
    package private(set) var nativeID: String
    package let view: View
    let hostView: ReactHostView
    var environment: ReactSurfaceEnvironment
    /// The style last applied, so an update touches only the props it
    /// changes. It starts as a fresh view's own props.
    private var appliedStyle = MountViewStyle()

    init(
        tag: Int,
        componentName: String,
        nativeID: String,
        hostView: ReactHostView
    ) {
        self.tag = tag
        self.componentName = componentName
        self.nativeID = nativeID
        self.view = hostView
        self.hostView = hostView
        self.environment = ReactSurfaceEnvironment()
    }

    package func apply(_ snapshot: MountComponentSnapshot) {
        guard let snapshot = snapshot.viewSnapshot else { return }
        nativeID = snapshot.nativeID
        hostView.nativeID = snapshot.nativeID
        view.frame = snapshot.frame
        if let style = snapshot.style {
            applyStyle(style)
        }
    }

    package func updateEnvironment(_ environment: ReactSurfaceEnvironment) {
        self.environment = environment
    }

    package func mountChild(_ child: View, at index: Int) {
        view.insertSubview(child, at: index)
    }

    /// A view without commands ignores them, as React Native's iOS component
    /// views do for a command they don't define.
    package func receiveCommand(_ name: String, arguments: ReactCommandArguments) {}

    private func applyStyle(_ style: MountViewStyle) {
        let old = appliedStyle
        guard style != old else { return }
        appliedStyle = style
        if style.opacity != old.opacity {
            view.alphaValue = style.opacity
        }
        if style.transform != old.transform {
            view.transform = style.transform
        }
        if style.hidesBackface != old.hidesBackface {
            view.isHidden = style.hidesBackface
        }
        if style.backgroundColor != old.backgroundColor {
            view.backgroundColor = style.backgroundColor
        }
        if style.cornerRadius != old.cornerRadius {
            view.cornerRadius = style.cornerRadius
        }
        if style.border != old.border {
            view.border = style.border
        }
        if style.clipsToBounds != old.clipsToBounds {
            view.clipsToBounds = style.clipsToBounds
        }
        if style.shadow != old.shadow {
            view.shadow = style.shadow
        }
        if style.pointerEvents != old.pointerEvents {
            hostView.pointerEvents = style.pointerEvents
        }
        if style.hitSlop != old.hitSlop {
            hostView.hitSlop = style.hitSlop
        }
        if style.cursor != old.cursor {
            hostView.cursor = style.cursor
        }
    }
}

@MainActor
package final class ReactRootComponentView: ReactBaseComponentView {
    init(tag: Int, view: ReactRootView) {
        super.init(tag: tag, componentName: "RootView", nativeID: "", hostView: view)
    }
}

@MainActor
package final class ReactViewComponentView: ReactBaseComponentView {}

@MainActor
package final class ReactParagraphComponentView: ReactBaseComponentView {
    /// The same object as `view`, held typed so text can be applied to it.
    private let paragraphView: ReactParagraphView

    init(tag: Int, componentName: String, nativeID: String, paragraphView: ReactParagraphView) {
        self.paragraphView = paragraphView
        super.init(
            tag: tag, componentName: componentName, nativeID: nativeID, hostView: paragraphView)
    }

    package override func apply(_ snapshot: MountComponentSnapshot) {
        super.apply(snapshot)
        guard case .text(_, let text, let attributes) = snapshot
        else { return }
        paragraphView.applyText(text, attributes: attributes)
        let aligned = pixelAlignedEnclosing(view.frame, scale: environment.backingScaleFactor)
        if aligned != view.frame {
            view.frame = aligned
        }
    }

    package override func updateEnvironment(_ environment: ReactSurfaceEnvironment) {
        super.updateEnvironment(environment)
        let aligned = pixelAlignedEnclosing(view.frame, scale: environment.backingScaleFactor)
        if aligned != view.frame {
            view.frame = aligned
        }
    }

}

@MainActor
package enum ReactComponentViewFactory {
    static func root(tag: Int, view: ReactRootView) -> any ReactComponentView {
        ReactRootComponentView(tag: tag, view: view)
    }

    static func make(
        tag: Int,
        componentName: String,
        snapshot: MountComponentSnapshot,
        touchHandler: ReactSurfaceTouchHandler
    ) -> ReactBaseComponentView {
        let nativeID = snapshot.viewSnapshot?.nativeID ?? ""
        let component: ReactBaseComponentView
        switch snapshot.kind {
        case .image:
            component = ReactImageComponentView(
                tag: tag, componentName: componentName, nativeID: nativeID)
        case .text:
            component = ReactParagraphComponentView(
                tag: tag,
                componentName: componentName,
                nativeID: nativeID,
                paragraphView: ReactParagraphView(reactTag: tag))
        case .scrollView:
            component = ReactScrollComponentView(
                tag: tag, componentName: componentName, nativeID: nativeID,
                touchHandler: touchHandler)
        case .root, .view, .other:
            component = ReactViewComponentView(
                tag: tag,
                componentName: componentName,
                nativeID: nativeID,
                hostView: ReactHostView(reactTag: tag))
        }
        component.hostView.touchHandler = touchHandler
        return component
    }
}

private func pixelAlignedEnclosing(_ rect: Rect, scale: BackingScaleFactor) -> Rect {
    let pixelsPerPoint = Swift.max(Double(scale.backingPixelsPerPoint), 1)
    let minX = (rect.origin.x * pixelsPerPoint).rounded(.down) / pixelsPerPoint
    let minY = (rect.origin.y * pixelsPerPoint).rounded(.down) / pixelsPerPoint
    let maxX = ((rect.origin.x + rect.size.width) * pixelsPerPoint).rounded(.up) / pixelsPerPoint
    let maxY = ((rect.origin.y + rect.size.height) * pixelsPerPoint).rounded(.up) / pixelsPerPoint
    return Rect(
        x: minX,
        y: minY,
        width: Swift.max(0, maxX - minX),
        height: Swift.max(0, maxY - minY)
    )
}
