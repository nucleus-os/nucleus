// Properties that follow other layers' presented values.

package import NucleusAnimation

/// Set or remove what one property of a layer follows.
package struct PropertyLinkChange: Equatable, Sendable {
    package var target: PropertyLink.Input
    package var link: PropertyLink?

    package init(layer: UInt64, property: LinkedProperty, link: PropertyLink?) {
        target = PropertyLink.Input(layer: layer, property: property)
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
        var target: PropertyLink.Input
        var link: PropertyLink
    }

    private(set) var entries: [Entry] = []
    /// The positions in `entries` that read a layer, ascending.
    private(set) var readers: [UInt64: [Int]] = [:]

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
    private init(_ links: [PropertyLink.Input: PropertyLink]) throws(PropertyLinkError) {
        enum Mark { case open, done }
        var marks: [PropertyLink.Input: Mark] = [:]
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
                let input = link.inputs[next]
                guard links[input] != nil else { continue }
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
        for (position, entry) in entries.enumerated() {
            for layer in Set(entry.link.inputs.map(\.layer)) {
                readers[layer, default: []].append(position)
            }
        }
    }
}

extension LayerTree {
    /// Bring linked properties up to date with what they follow, visiting only
    /// what `touched` layers reach, or every link when nil. Returns whether any
    /// changed.
    @discardableResult
    mutating func resolveLinks(touching touched: Set<UInt64>? = nil) -> Bool {
        guard !links.isEmpty else { return false }
        var positions: [Int]
        if let touched {
            // Whichever is shorter: a commit can touch thousands of layers.
            var found = Set<Int>()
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
    mutating func unlink(_ target: PropertyLink.Input) {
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
            // What it follows is gone: the model stands.
            guard let layer = layers[input.layer] else { break }
            inputs.append(layer.presentedValue(of: input.property))
            isMoving = isMoving || layer.isMoving(input.property)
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
