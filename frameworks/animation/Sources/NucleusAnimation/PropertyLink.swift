/// A property of a layer that can follow others, and that others can follow.
package enum LinkedProperty: UInt8, CaseIterable, Sendable {
    case positionX
    case positionY
    case width
    case height
    case opacity
    case cornerRadius
    case scrollOffsetX
    case scrollOffsetY
    /// How strongly a backdrop material covers what is behind it.
    case materialOpacity
    /// The rest compose a transform on top of the layer's own.
    case translationX
    case translationY
    case scaleX
    case scaleY
    case rotation

    /// Whether another property can follow it. The composed transform can only
    /// be followed through what drives it.
    package var canBeFollowed: Bool {
        switch self {
        case .translationX, .translationY, .scaleX, .scaleY, .rotation: false
        default: true
        }
    }
}

/// A bounded calculation over a link's inputs, in postfix order. It has no
/// state and reads no clock, so the UI and every display get one answer.
package struct PropertyExpression: Equatable, Sendable {
    /// One corner of a piecewise linear function.
    package struct Knot: Equatable, Sendable {
        package var input: Double
        package var value: Double
        package init(_ input: Double, _ value: Double) {
            self.input = input
            self.value = value
        }
    }

    package enum Operation: Equatable, Sendable {
        case input(Int)
        case constant(Double)
        case add
        case subtract
        case multiply
        case minimum
        case maximum
        /// Maps a value through corners in ascending order, and keeps the first
        /// or last corner's value outside them.
        case interpolate([Knot])
    }

    package static let maximumOperations = 32
    package static let maximumDepth = 8
    package static let maximumKnots = 16

    package private(set) var operations: [Operation]

    private init(_ operations: [Operation]) { self.operations = operations }

    /// The link's input number `index`.
    package static func input(_ index: Int = 0) -> Self { Self([.input(index)]) }
    package static func constant(_ value: Double) -> Self { Self([.constant(value)]) }

    package static func + (one: Self, other: Self) -> Self { one.with(other, .add) }
    package static func - (one: Self, other: Self) -> Self { one.with(other, .subtract) }
    package static func * (one: Self, other: Self) -> Self { one.with(other, .multiply) }
    package static func minimum(_ one: Self, _ other: Self) -> Self { one.with(other, .minimum) }
    package static func maximum(_ one: Self, _ other: Self) -> Self { one.with(other, .maximum) }

    package func interpolated(_ knots: [Knot]) -> Self {
        Self(operations + [.interpolate(knots)])
    }

    private func with(_ other: Self, _ operation: Operation) -> Self {
        Self(operations + other.operations + [operation])
    }

    /// Whether it is within bounds and calculates one value from `inputs`
    /// inputs.
    package func isValid(inputs: Int) -> Bool {
        guard operations.count <= Self.maximumOperations else { return false }
        var depth = 0
        for operation in operations {
            switch operation {
            case .input(let index):
                guard index >= 0, index < inputs else { return false }
                depth += 1
            case .constant(let value):
                guard value.isFinite else { return false }
                depth += 1
            case .add, .subtract, .multiply, .minimum, .maximum:
                guard depth >= 2 else { return false }
                depth -= 1
            case .interpolate(let knots):
                guard depth >= 1, !knots.isEmpty, knots.count <= Self.maximumKnots,
                    knots.allSatisfy({ $0.input.isFinite && $0.value.isFinite }),
                    zip(knots, knots.dropFirst()).allSatisfy({ $0.input < $1.input })
                else { return false }
            }
            guard depth <= Self.maximumDepth else { return false }
        }
        return depth == 1
    }

    /// The value for `inputs`, or nil when it overflows. The expression must be
    /// valid for them.
    package func value(_ inputs: [Double]) -> Double? {
        var stack = InlineArray<8, Double>(repeating: 0)
        var depth = 0
        for operation in operations {
            switch operation {
            case .input(let index):
                stack[depth] = inputs[index]
                depth += 1
            case .constant(let value):
                stack[depth] = value
                depth += 1
            case .interpolate(let knots):
                stack[depth - 1] = Self.interpolate(stack[depth - 1], knots)
            case .add, .subtract, .multiply, .minimum, .maximum:
                depth -= 1
                let one = stack[depth - 1]
                let other = stack[depth]
                stack[depth - 1] =
                    switch operation {
                    case .add: one + other
                    case .subtract: one - other
                    case .multiply: one * other
                    case .minimum: min(one, other)
                    default: max(one, other)
                    }
            }
        }
        return stack[0].isFinite ? stack[0] : nil
    }

    private static func interpolate(_ input: Double, _ knots: [Knot]) -> Double {
        guard input > knots[0].input else { return knots[0].value }
        for index in 1..<max(knots.count, 1) where input < knots[index].input {
            let low = knots[index - 1]
            let high = knots[index]
            return low.value
                + (high.value - low.value) * (input - low.input) / (high.input - low.input)
        }
        return knots[knots.count - 1].value
    }
}

/// What a property follows: other layers' presented properties, through an
/// expression. It stays until it is replaced or removed, and holds at rest as
/// it does in motion.
package struct PropertyLink: Equatable, Sendable {
    package struct Input: Hashable, Sendable {
        package var layer: UInt64
        package var property: LinkedProperty
        package init(layer: UInt64, property: LinkedProperty) {
            self.layer = layer
            self.property = property
        }
    }

    package static let maximumInputs = 4

    package var inputs: [Input]
    package var expression: PropertyExpression

    package init(inputs: [Input], expression: PropertyExpression) {
        self.inputs = inputs
        self.expression = expression
    }

    package var isValid: Bool {
        inputs.count <= Self.maximumInputs && inputs.allSatisfy(\.property.canBeFollowed)
            && expression.isValid(inputs: inputs.count)
    }
}
