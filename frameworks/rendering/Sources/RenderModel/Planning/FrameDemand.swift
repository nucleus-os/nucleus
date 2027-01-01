/// The layers that could contribute to one target. Keep IDs alone so the
/// display never holds publication credit or client resources for this test.
package struct FrameDemand {
    private var visible = Set<UInt64>()
    private var unpublished = Set<UInt64>()
    private var movingLinks = false
    private var hosts: [ContextID: Set<UInt64>] = [:]
    private var hosted: [UInt64: ContextID] = [:]
    private var target: RenderTarget?
    private var revision: UInt64?
    package private(set) var lastChange: UInt64 = 0
    package private(set) var animating = false

    package init() {}

    /// Called before publication drains the model delta, including changes
    /// made at a latch or when an animation finishes on a different output.
    package mutating func update(_ tree: LayerTree, revision: UInt64, target: RenderTarget) {
        let reset = self.target != target
        guard reset || self.revision != revision else { return }
        if reset {
            self = Self()
            self.target = target
            lastChange = revision
        }
        self.revision = revision
        var edits = reset ? Set(tree.layers.keys) : tree.layers.changed
        // A layer created and removed before publication cancels out of
        // the publisher's delta. Forget any provisional record we saw.
        for id in unpublished where tree.get(id) == nil { edits.insert(id) }
        unpublished = tree.layers.created
        // A host's appearance moves the roots of a different context with
        // it. Include the old roots even when the host itself disappeared.
        for id in edits {
            if let old = hosted.removeValue(forKey: id) {
                hosts[old]?.remove(id)
                if hosts[old]?.isEmpty == true { hosts[old] = nil }
                edits.formUnion(tree.roots(for: old))
            }
            if case .remoteHost(let context) = tree.get(id)?.kind {
                hosted[id] = context
                hosts[context, default: []].insert(id)
            }
        }
        let changed = descendants(of: edits, in: tree)
        let motion = descendants(of: tree.layers.animated, in: tree)
        // Linked values can move a follower outside the source's branch.
        // Until every such extent is known, include the entire target.
        let hadMovingLinks = movingLinks
        movingLinks = tree.hasMovingLinks
        if movingLinks || hadMovingLinks { lastChange = revision }
        animating = movingLinks
        for id in changed.union(motion) {
            let old = visible.contains(id)
            let new = reaches(id, in: tree, on: target)
            if old != new {
                if new { visible.insert(id) } else { visible.remove(id) }
            }
            if changed.contains(id) && (old || new) { lastChange = revision }
            if new && motion.contains(id) { animating = true }
        }
    }

    private func descendants(of seeds: Set<UInt64>, in tree: LayerTree) -> Set<UInt64> {
        var found = seeds
        var pending = Array(seeds)
        while let id = pending.popLast() {
            guard let layer = tree.get(id) else { continue }
            if case .remoteHost(let context) = layer.kind {
                for root in tree.roots(for: context) where found.insert(root).inserted {
                    pending.append(root)
                }
            } else {
                for child in layer.children where found.insert(child).inserted {
                    pending.append(child)
                }
            }
        }
        return found
    }

    private func reaches(_ id: UInt64, in tree: LayerTree, on target: RenderTarget) -> Bool {
        guard let leaf = tree.get(id) else { return false }
        var path = [leaf]
        var layer = leaf
        while layer.rootContext != compositorContextId {
            let parent: UInt64
            if let id = layer.parent {
                parent = id
            } else if let context = layer.rootContext, let owners = hosts[context] {
                guard owners.count == 1, let host = owners.first else { return true }
                parent = host
            } else {
                return false
            }
            guard path.count < 128, let next = tree.get(parent) else { return true }
            path.append(next)
            layer = next
        }

        // A stationary surface can end exactly at the next display's edge.
        // Use the same pixel alignment as emission there. Padding the motion
        // envelope would wake both displays on every fullscreen commit.
        if leaf.model.visualStyle?.shadow == nil, !leaf.presentation.backgroundEffect,
            path.allSatisfy({ $0.animations.isEmpty && $0.presentation.linked.isEmpty }),
            let reaches = stationary(path, on: target)
        {
            return reaches
        }

        // Use the walk's geometry and resizing rules.
        // Ignore occlusion and clips. A covered source can still feed glass.
        var frame: ParentFrame?
        var transforms: [M44] = []
        for layer in path.reversed() {
            let geometry = resolveLayerGeometry(
                layer.model.properties, layer.presentation, transform: layer.composedTransform(),
                in: frame)
            frame = ParentFrame(model: layer.model.properties.bounds, presented: geometry.bounds)
            var local = geometry.localMatrix
            if layer.id != id {
                switch layer.kind {
                case .remoteHost: break
                default:
                    local = layerContentMatrix(local, layer)
                }
            }
            guard local.is2DAffine, local.c0.x.isFinite, local.c1.y.isFinite,
                local.c3.x.isFinite, local.c3.y.isFinite
            else { return true }
            transforms.append(local)
        }
        guard let bounds = frame?.presented else { return true }
        var x: ClosedRange<Float> = 0...max(0, bounds.w)
        var y: ClosedRange<Float> = 0...max(0, bounds.h)
        if let shadow = leaf.model.visualStyle?.shadow {
            let reach = max(0, shadow.spreadRadius) + 1.5 * max(0, shadow.blurRadius)
            x = min(0, shadow.offsetX - reach)...(x.upperBound + max(0, shadow.offsetX + reach))
            y = min(0, shadow.offsetY - reach)...(y.upperBound + max(0, shadow.offsetY + reach))
        }
        for (layer, matrix) in zip(path, transforms.reversed()) {
            guard sweep(layer, matrix: matrix, x: &x, y: &y),
                x.lowerBound.isFinite, x.upperBound.isFinite,
                y.lowerBound.isFinite, y.upperBound.isFinite
            else { return true }
        }
        let output = target.logicalRect
        // Include pixel alignment down the path and the outer filter fringe.
        let pad = Double(path.count + 2) / target.fractionalScale
        return Double(x.lowerBound) < output.maxX + pad && Double(x.upperBound) > output.x - pad
            && Double(y.lowerBound) < output.maxY + pad && Double(y.upperBound) > output.y - pad
    }

    private func stationary(_ path: [Layer], on target: RenderTarget) -> Bool? {
        var matrix = M44.identity
        var origin: AlignedOrigin?
        var frame: ParentFrame?
        var clip = ClipState.none
        let grid = PixelGrid(target)
        for layer in path.reversed() {
            guard
                let input = lowerLayerInput(
                    layerId: layer.id, model: layer.model.properties,
                    presentation: layer.presentation,
                    content: layer.content, parentMatrix: matrix, parentOpacity: 1,
                    parentClip: clip, parentFrame: frame, layerOpacity: 1, grid: grid,
                    origin: origin, atRest: true)
            else { return false }
            guard input.aligned else { return nil }
            if layer.id == path.first?.id {
                guard let rect = PresentationWalk.physicalRect(input, target) else { return false }
                return rect.x < Float(target.pixelSize.width) && rect.x + rect.w > 0
                    && rect.y < Float(target.pixelSize.height) && rect.y + rect.h > 0
            }
            frame = ParentFrame(model: layer.model.properties.bounds, presented: input.bounds)
            clip = input.clip
            matrix = input.worldMatrix
            origin = input.origin
            if case .remoteHost = layer.kind { continue }
            matrix = layerContentMatrix(matrix, layer)
            origin = origin?.scrolled(by: layer.effectiveScrollOffset(), on: grid)
        }
        return false
    }

    /// Map the entire reachable rectangle, including overshoot, up one edge.
    /// Unsupported motion needs a frame on every output.
    private func sweep(
        _ layer: Layer, matrix: M44, x: inout ClosedRange<Float>, y: inout ClosedRange<Float>
    ) -> Bool {
        guard matrix.c0.y == 0, matrix.c1.x == 0,
            layer.presentation.linked.isEmpty
        else { return false }
        var sx = matrix.c0.x...matrix.c0.x
        var sy = matrix.c1.y...matrix.c1.y
        var tx = matrix.c3.x...matrix.c3.x
        var ty = matrix.c3.y...matrix.c3.y
        for record in layer.animations {
            guard record.interrupted == nil else { return false }
            let motion = record.animation
            switch motion.keyPath {
            case .opacity, .cornerRadius: continue
            case .positionX, .positionY:
                guard case .none = layer.model.properties.resizing,
                    let range = motion.range(of: 0)
                else { return false }
                let position = layer.effectivePosition()
                if motion.keyPath == .positionX {
                    tx = tx.adding(range, relativeTo: position.x)
                } else {
                    ty = ty.adding(range, relativeTo: position.y)
                }
            case .transform:
                guard case .none = layer.model.properties.resizing,
                    layer.effectiveAnchorPoint() == Point2D(),
                    layer.presentation.override_?.componentTransform == nil,
                    layer.effectiveScrollOffset() == Point2D(),
                    let scaleX = motion.range(of: 0), let scaleY = motion.range(of: 5),
                    let dx = motion.range(of: 12), let dy = motion.range(of: 13)
                else { return false }
                for i in 0..<16 where i != 0 && i != 5 && i != 12 && i != 13 {
                    let value = M44.identity[component: i]
                    guard motion.range(of: i) == value...value else { return false }
                }
                sx = scaleX
                sy = scaleY
                tx = tx.adding(dx, relativeTo: layer.effectiveTransform().c3.x)
                ty = ty.adding(dy, relativeTo: layer.effectiveTransform().c3.y)
            default: return false
            }
        }
        guard sx.lowerBound.isFinite, sx.upperBound.isFinite, sy.lowerBound.isFinite,
            sy.upperBound.isFinite, tx.lowerBound.isFinite, tx.upperBound.isFinite,
            ty.lowerBound.isFinite, ty.upperBound.isFinite
        else { return false }
        x = x.mapped(scale: sx, translation: tx)
        y = y.mapped(scale: sy, translation: ty)
        return true
    }
}

extension ClosedRange where Bound == Float {
    fileprivate func adding(_ range: Self, relativeTo value: Float) -> Self {
        (lowerBound + (range.lowerBound - value))...(upperBound + (range.upperBound - value))
    }

    fileprivate func mapped(scale: Self, translation: Self) -> Self {
        let a = lowerBound * scale.lowerBound
        let b = lowerBound * scale.upperBound
        let c = upperBound * scale.lowerBound
        let d = upperBound * scale.upperBound
        let low = Swift.min(a, b, c, d) + translation.lowerBound
        return low...(Swift.max(a, b, c, d) + translation.upperBound)
    }
}
