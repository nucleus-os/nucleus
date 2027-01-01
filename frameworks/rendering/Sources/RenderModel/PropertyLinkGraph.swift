// Properties that follow other layers' presented values.

package import BitmeadowAnimation

/// Set or remove what one property of a layer follows.
package struct PropertyLinkChange: Equatable, Sendable {
    package var target: LayerProperty
    package var link: PropertyLink?

    package init(layer: UInt64, property: LinkedProperty, link: PropertyLink?) {
        target = LayerProperty(layer, property)
        self.link = link
    }
}

package enum PropertyLinkError: Error, Equatable, Sendable {
    /// An expression out of bounds, or an input nothing can follow.
    case invalid
    /// The property would follow itself.
    case cycle
    /// The layer that would follow does not exist.
    case missingLayer
}

/// The values a layer's links give it. They cover what its model and its
/// animations say, and leave both alone.
package struct LinkedValues: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        var property: LinkedProperty
        var value: Float
        /// Whether something it follows is still in motion.
        var isMoving: Bool
    }

    private(set) var entries: [Entry] = []

    package init() {}

    package var isEmpty: Bool { entries.isEmpty }
    package var isMoving: Bool { entries.contains(where: \.isMoving) }

    package subscript(property: LinkedProperty) -> Float? {
        for entry in entries where entry.property == property { return entry.value }
        return nil
    }

    func entry(_ property: LinkedProperty) -> Entry? {
        entries.first { $0.property == property }
    }

    mutating func set(_ property: LinkedProperty, to entry: Entry?) {
        entries.removeAll { $0.property == property }
        if let entry { entries.append(entry) }
    }

    /// The transform the links compose on top of the layer's own, if any.
    var transform: M44? {
        var composes = false
        func component(_ property: LinkedProperty, _ rest: Float) -> Float {
            guard let value = self[property] else { return rest }
            composes = true
            return value
        }
        let x = component(.translationX, 0)
        let y = component(.translationY, 0)
        let scaleX = component(.scaleX, 1)
        let scaleY = component(.scaleY, 1)
        let rotation = component(.rotation, 0)
        guard composes else { return nil }
        return M44.translate(x, y, 0).concat(M44.rotateZ(rotation))
            .concat(M44.scale(scaleX, scaleY, 1))
    }
}

/// Every link of a tree, ordered so that each comes after those it follows.
package struct PropertyLinkGraph: Sendable {
    struct Entry: Sendable {
        var target: LayerProperty
        var link: PropertyLink
    }

    private(set) var entries: [Entry] = []
    /// The positions in `entries` that read a layer, ascending.
    private(set) var readers: [UInt64: [Int]] = [:]
    /// The positions in `entries` that follow repeating time, ascending.
    private(set) var looping: [Int] = []

    package var isEmpty: Bool { entries.isEmpty }
    package var count: Int { entries.count }

    /// The graph after `changes`.
    func applying(_ changes: [PropertyLinkChange]) throws(PropertyLinkError) -> Self {
        var links = Dictionary(uniqueKeysWithValues: entries.map { ($0.target, $0.link) })
        for change in changes {
            if let link = change.link, !link.isValid { throw .invalid }
            links[change.target] = change.link
        }
        return try Self(links)
    }

    /// The graph without the links of layers that are gone.
    func keeping(_ isAlive: (UInt64) -> Bool) -> Self {
        guard !entries.allSatisfy({ isAlive($0.target.layer) }) else { return self }
        var graph = Self()
        graph.entries = entries.filter { isAlive($0.target.layer) }
        graph.index()
        return graph
    }

    private init() {}

    static let empty = Self()

    /// Orders `links` by depth-first search, from targets in a fixed order.
    private init(_ links: [LayerProperty: PropertyLink]) throws(PropertyLinkError) {
        enum Mark { case open, done }
        var marks: [LayerProperty: Mark] = [:]
        let targets = links.keys.sorted {
            ($0.layer, $0.property.rawValue) < ($1.layer, $1.property.rawValue)
        }
        for target in targets where marks[target] == nil {
            // Each step visits a property's next input, so a long chain costs
            // no stack.
            var path = [(target: target, next: 0)]
            marks[target] = .open
            while let (current, next) = path.last {
                guard let link = links[current] else { preconditionFailure("a target has a link") }
                guard next < link.inputs.count else {
                    marks[current] = .done
                    entries.append(Entry(target: current, link: link))
                    path.removeLast()
                    continue
                }
                path[path.count - 1].next += 1
                guard case .property(let input) = link.inputs[next], links[input] != nil
                else { continue }
                switch marks[input] {
                case .open: throw .cycle
                case .done: continue
                case nil:
                    marks[input] = .open
                    path.append((input, 0))
                }
            }
        }
        index()
    }

    private mutating func index() {
        readers = [:]
        looping = []
        for (position, entry) in entries.enumerated() {
            for input in entry.link.inputs {
                switch input {
                case .property(let source):
                    if readers[source.layer]?.last != position {
                        readers[source.layer, default: []].append(position)
                    }
                case .cycle:
                    if looping.last != position { looping.append(position) }
                }
            }
        }
    }
}

extension LayerTree {
    /// A cycle or a reader of a moving source can move layers outside the
    /// source's branch. Static links alone impose no continuous demand.
    package var hasMovingLinks: Bool {
        guard !links.isEmpty else { return false }
        return isLooping || layers.animated.contains { links.readers[$0] != nil }
    }

    /// Bring linked properties up to date with what they follow, visiting only
    /// what `touched` layers reach, or every link when nil. A new `time`, in
    /// nanoseconds on the presentation clock, visits what loops too. Returns
    /// whether any changed.
    @discardableResult
    mutating func resolveLinks(
        touching touched: Set<UInt64>? = nil, at time: UInt64? = nil
    ) -> Bool {
        if let time { linkTime = time }
        guard !links.isEmpty else { return false }
        var positions: [Int]
        if let touched {
            // Whichever is shorter: a commit can touch thousands of layers.
            var found = Set(time == nil ? [] : links.looping)
            if touched.count <= links.readers.count {
                for layer in touched { found.formUnion(links.readers[layer] ?? []) }
            } else {
                for (layer, readers) in links.readers where touched.contains(layer) {
                    found.formUnion(readers)
                }
            }
            positions = found.sorted()
        } else {
            positions = Array(links.entries.indices)
        }
        var changed = false
        var cursor = 0
        while cursor < positions.count {
            let position = positions[cursor]
            cursor += 1
            let entry = links.entries[position]
            guard resolve(entry) else { continue }
            changed = true
            // What follows this layer comes later in the order.
            for reader in links.readers[entry.target.layer] ?? [] where reader > position {
                let index = positions[cursor...].firstIndex { $0 >= reader } ?? positions.count
                if index == positions.count || positions[index] != reader {
                    positions.insert(reader, at: index)
                }
            }
        }
        return changed
    }

    /// Give a property that follows nothing back to its animation or model.
    mutating func unlink(_ target: LayerProperty) {
        guard layers[target.layer]?.presentation.linked[target.property] != nil else { return }
        layers.update(target.layer) { layer in
            layer.presentation.linked.set(target.property, to: nil)
            layer.damage.flags.property = true
        }
    }

    /// Returns whether the target presents something else now.
    private mutating func resolve(_ entry: PropertyLinkGraph.Entry) -> Bool {
        guard let target = layers[entry.target.layer] else { return false }
        let property = entry.target.property
        var next: LinkedValues.Entry?
        var inputs: [Double] = []
        var isMoving = false
        for input in entry.link.inputs {
            switch input {
            case .property(let source):
                // What it follows is gone: the model stands.
                guard let layer = layers[source.layer] else { continue }
                inputs.append(layer.presentedValue(of: source.property))
                isMoving = isMoving || layer.isMoving(source.property)
            case .cycle(let cycle):
                inputs.append(cycle.phase(at: linkTime))
                isMoving = true
            }
        }
        if inputs.count == entry.link.inputs.count, let value = entry.link.expression.value(inputs)
        {
            let bounded = property.bounded(Float(value))
            if bounded.isFinite {
                next = LinkedValues.Entry(property: property, value: bounded, isMoving: isMoving)
            }
        }
        guard target.presentation.linked.entry(property) != next else { return false }
        layers.update(entry.target.layer) { layer in
            layer.presentation.linked.set(property, to: next)
            layer.damage.flags.property = true
        }
        return true
    }
}

// MARK: - Loops that show

extension LayerTree {
    /// Whether later times show something else because a link follows repeating
    /// time. A loop nobody can see does not count, so it asks for no frames. It
    /// needs none to resume: whatever brings it into view is a change of its
    /// own, and its phase follows from the time.
    package var isLooping: Bool {
        guard let first = links.looping.first else { return false }
        // What a loop drives comes later in the order, so go backwards.
        var needed = Set<LayerProperty>()
        for position in (first..<links.entries.count).reversed() {
            let entry = links.entries[position]
            guard needed.contains(entry.target) || canShow(entry.target) else { continue }
            for input in entry.link.inputs {
                switch input {
                case .property(let source): needed.insert(source)
                case .cycle: return true
                }
            }
        }
        return false
    }

    /// Whether a change of `target` could be seen. It may move its layer into
    /// view, so what counts is whether the layer's container shows: neither
    /// transparent nor clipped away by what contains it.
    private func canShow(_ target: LayerProperty) -> Bool {
        guard let layer = layers[target.layer] else { return false }
        if target.property != .opacity, layer.effectiveOpacity() <= 0 { return false }
        // The container's bounds, in the space of the ancestor reached so far.
        var rect: (x: Float, y: Float, w: Float, h: Float)?
        var isExact = true
        var current = layer
        while let id = current.parent {
            guard let parent = layers[id] else { return false }
            if parent.effectiveOpacity() <= 0 { return false }
            let properties = parent.model.properties
            let bounds = parent.effectiveBounds()
            if let shown = rect {
                let scroll = parent.effectiveScrollOffset()
                rect = (shown.x - scroll.x, shown.y - scroll.y, shown.w, shown.h)
            } else {
                rect = (0, 0, bounds.w, bounds.h)
                // Something without a size of its own can still hold others.
                isExact = bounds.w > 0 && bounds.h > 0
            }
            // Autoresizing resolves only while a frame is planned.
            if case .none = properties.resizing {} else { isExact = false }
            guard isExact, let shown = rect else { return isAttached(parent) }
            if properties.clip != nil,
                shown.x >= bounds.w || shown.y >= bounds.h || shown.x + shown.w <= 0
                    || shown.y + shown.h <= 0
            {
                return false
            }
            let mapped = M44.layerComposition(
                position: parent.effectivePosition(), anchorPoint: parent.effectiveAnchorPoint(),
                transform: parent.composedTransform(), width: bounds.w, height: bounds.h
            ).mapRect(shown.x, shown.y, shown.w, shown.h)
            rect = (mapped.x, mapped.y, mapped.w, mapped.h)
            current = parent
        }
        return current.rootContext != nil
    }

    /// Whether `layer` is under a root, and nothing on the way is transparent.
    private func isAttached(_ layer: Layer) -> Bool {
        var current = layer
        while let id = current.parent {
            guard let parent = layers[id], parent.effectiveOpacity() > 0 else { return false }
            current = parent
        }
        return current.rootContext != nil
    }
}

extension M44 {
    /// A layer's local to parent matrix: `transform` applied around the anchor
    /// (0 to 1 of the bounds), then translated to `position`.
    package static func layerComposition(
        position: Point2D, anchorPoint: Point2D, transform: M44, width: Float, height: Float
    ) -> M44 {
        let ox = anchorPoint.x * width
        let oy = anchorPoint.y * height
        return M44.translate(position.x + ox, position.y + oy, 0)
            .concat(transform)
            .concat(.translate(-ox, -oy, 0))
    }
}

extension LinkedProperty {
    fileprivate func bounded(_ value: Float) -> Float {
        switch self {
        case .opacity, .materialOpacity: min(max(value, 0), 1)
        case .width, .height, .cornerRadius: max(value, 0)
        default: value
        }
    }
}

extension RenderAnimationKeyPath {
    fileprivate func drives(_ property: LinkedProperty) -> Bool {
        switch self {
        case .positionX: property == .positionX
        case .positionY: property == .positionY
        case .boundsWidth: property == .width
        case .boundsHeight: property == .height
        case .opacity: property == .opacity
        case .cornerRadius: property == .cornerRadius
        case .scrollOffsetX: property == .scrollOffsetX
        case .scrollOffsetY: property == .scrollOffsetY
        case .frame:
            property == .positionX || property == .positionY || property == .width
                || property == .height
        default: false
        }
    }
}

extension Layer {
    /// What the layer shows for a property that can be followed.
    fileprivate func presentedValue(of property: LinkedProperty) -> Double {
        let value: Float =
            switch property {
            case .positionX: effectivePosition().x
            case .positionY: effectivePosition().y
            case .width: effectiveBounds().w
            case .height: effectiveBounds().h
            case .opacity: effectiveOpacity()
            case .cornerRadius: effectiveCornerRadii().0
            case .scrollOffsetX: effectiveScrollOffset().x
            case .scrollOffsetY: effectiveScrollOffset().y
            case .materialOpacity: effectiveMaterialOpacity()
            case .translationX, .translationY, .scaleX, .scaleY, .rotation:
                preconditionFailure("a valid link cannot follow a composed transform")
            }
        return Double(value)
    }

    fileprivate func isMoving(_ property: LinkedProperty) -> Bool {
        if let entry = presentation.linked.entry(property) { return entry.isMoving }
        return animations.contains { $0.keyPath.drives(property) }
    }
}
