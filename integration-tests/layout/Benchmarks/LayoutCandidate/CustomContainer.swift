/// A container whose arrangement is written outside the solver. It follows
/// the same protocol as the built-in line: offer space, read sizes, place.
open class CustomContainer: CandidateView {
    /// The content size for these bounds. Measure children through
    /// `children`, which answers repeated questions without running them.
    open func size(_ children: Children, _ bounds: Bounds) -> Extent { Extent() }
    /// Place every child inside the content size.
    open func place(_ children: Children, in size: Extent) {}
}

/// A container's children for the length of one callback.
public struct Children {
    private let host: LayoutHost
    private let node: Int
    private let origin: Extent
    public let count: Int

    init(host: LayoutHost, node: Int, origin: Extent, count: Int) {
        self.host = host
        self.node = node
        self.origin = origin
        self.count = count
    }

    /// A child's size when it may be up to this large.
    public func measure(_ index: Int, maxWidth: Double = .infinity, maxHeight: Double = .infinity)
        -> Extent
    {
        host.measureChild(index, of: node, Extent(width: maxWidth, height: maxHeight))
    }

    /// Assign a child's frame relative to the container's content.
    public func place(_ index: Int, x: Double, y: Double, size: Extent) {
        host.placeChild(
            index, of: node,
            Frame(
                x: coordinate(x + origin.width), y: coordinate(y + origin.height),
                width: extent(size.width), height: extent(size.height)))
    }
}

extension Tree {
    mutating func custom(_ node: Int, _ offer: Offer, _ pass: Pass) -> Extent {
        let insets = styles[node].insets
        let inner = offer.inset(insets)
        let bounds = Bounds(inner)
        let container = views[node] as! CustomContainer
        let children = Children(
            host: pass.host, node: node, origin: styles[node].insetStart,
            count: links[node].children.count)
        // Placement usually follows a size pass with the same offer.
        var size: Extent
        if let known = caches[node].lookup(offer, placed: false) {
            size = known
        } else {
            let content = pass.host.outside(&self) { container.size(children, bounds) }
            size = offer.constrain(
                Extent(
                    width: sum(content.width, insets.width),
                    height: sum(content.height, insets.height)))
        }
        if pass.places {
            let content = Extent(
                width: extent(size.width - insets.width),
                height: extent(size.height - insets.height))
            pass.host.outside(&self) { container.place(children, in: content) }
        }
        return size
    }

    mutating func measureChild(_ index: Int, of node: Int, _ limit: Extent, _ host: LayoutHost)
        -> Extent
    {
        let child = Int(links[node].children[index])
        let open = Offer(width: Axis(space: limit.width), height: Axis(space: limit.height))
        let offer = styles[child].resolve(open, base: Extent(width: .absent, height: .absent))
        return evaluate(child, offer, Pass(places: false, query: false, final: false, host: host))
    }

    mutating func placeChild(_ index: Int, of node: Int, _ frame: Frame, _ host: LayoutHost) {
        let child = Int(links[node].children[index])
        if frames[child] != frame {
            frames[child] = frame
            changed.append(Int32(child))
        }
        let offer = Offer(width: Axis(definite: frame.width), height: Axis(definite: frame.height))
        _ = evaluate(child, offer, Pass(places: true, query: false, final: true, host: host))
    }
}
