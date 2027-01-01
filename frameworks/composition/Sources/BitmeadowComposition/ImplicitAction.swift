package enum LayerAnimationKeyPath: Swift.CaseIterable, Swift.Hashable, Swift.Sendable {
    case none
    case opacity
    case cornerRadius
    case positionX
    case positionY
    case boundsW
    case boundsH
    case anchorPointX
    case anchorPointY
    case transform
    case scrollOffsetX
    case scrollOffsetY
    case borderTopWidth
    case borderRightWidth
    case borderBottomWidth
    case borderLeftWidth
}

package enum ImplicitActionKeyPath: Swift.Sendable {
    case frame
    case opacity
}

package enum ImplicitActionKind: Swift.Sendable {
    case spring
    case scalar
}

package struct ImplicitActionRow: Swift.Equatable, Swift.Sendable {
    package var role: LayerRole
    package var keyPath: ImplicitActionKeyPath
    package var kind: ImplicitActionKind
    package var mass: Swift.Float
    package var stiffness: Swift.Float
    package var damping: Swift.Float
    package var duration: Swift.Double
    package var c1x: Swift.Float
    package var c1y: Swift.Float
    package var c2x: Swift.Float
    package var c2y: Swift.Float
    package init(
        role: LayerRole = .generic, keyPath: ImplicitActionKeyPath = .frame,
        kind: ImplicitActionKind = .spring,
        mass: Swift.Float = 0, stiffness: Swift.Float = 0, damping: Swift.Float = 0,
        duration: Swift.Double = 0, c1x: Swift.Float = 0, c1y: Swift.Float = 0,
        c2x: Swift.Float = 0, c2y: Swift.Float = 0
    ) {
        self.role = role
        self.keyPath = keyPath
        self.kind = kind
        self.mass = mass
        self.stiffness = stiffness
        self.damping = damping
        self.duration = duration
        self.c1x = c1x
        self.c1y = c1y
        self.c2x = c2x
        self.c2y = c2y
    }
}

@MainActor
package protocol ImplicitActionRegistrar: AnyObject {
    func register(rows: Span<BitmeadowComposition.ImplicitActionRow>)
}
