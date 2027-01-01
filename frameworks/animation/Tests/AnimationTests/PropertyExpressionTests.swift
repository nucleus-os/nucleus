import BitmeadowAnimation
import Testing

@Suite struct PropertyExpressionTests {
    private typealias Expression = PropertyExpression

    @Test func aStickyHeaderStaysInItsSection() {
        // It rests at 300, holds at the top, and leaves with the section's end.
        let header = Expression.maximum(
            .constant(300), .minimum(.input(), .constant(900) - .constant(40)))
        #expect(header.isValid(inputs: 1))
        for (offset, top) in [(0, 300), (300, 300), (500, 500), (860, 860), (2_000, 860)] {
            #expect(header.value([Double(offset)]) == Double(top))
        }
    }

    @Test func corneredValuesHoldOutsideTheirRange() {
        let fade = Expression.input().interpolated([.init(0, 1), .init(50, 1), .init(100, 0)])
        for (offset, opacity) in [(-10.0, 1.0), (0, 1), (75, 0.5), (100, 0), (400, 0)] {
            #expect(fade.value([offset]) == opacity)
        }
        #expect(Expression.input().interpolated([.init(3, 7)]).value([9]) == 7)
    }

    @Test func arithmeticTakesItsInputsInOrder() {
        let expression = (.input(0) - .input(1)) * .constant(2) + .input(1)
        #expect(expression.isValid(inputs: 2))
        #expect(expression.value([10, 4]) == 16)
    }

    @Test func aCycleRepeatsWithoutDrift() {
        let cycle = PropertyCycle(period: 1_500_000_000)
        // A machine up for ten years, and one just started.
        let old: UInt64 = 210_000_000 * cycle.period
        for step in 0..<150 as Range<UInt64> {
            let time = step * 10_000_000
            #expect(cycle.phase(at: time) == Double(step) / 150)
            #expect(cycle.phase(at: old + time) == cycle.phase(at: time))
        }
        let late = PropertyCycle(period: 1_000, delay: 250)
        #expect(late.phase(at: 0) == 0.75)
        #expect(late.phase(at: 250) == 0)
        #expect(PropertyCycle(period: 1_000, delay: 1_250).phase(at: 500) == 0.25)
    }

    @Test func whatIsOutOfBoundsIsInvalid() {
        #expect(!Expression.input(1).isValid(inputs: 1))
        #expect(!Expression.input(-1).isValid(inputs: 1))
        #expect(!Expression.constant(.infinity).isValid(inputs: 0))
        let unordered: [Expression.Knot] = [.init(1, 0), .init(1, 5)]
        #expect(!Expression.input().interpolated(unordered).isValid(inputs: 1))
        #expect(!Expression.input().interpolated([]).isValid(inputs: 1))
        let many = (0...Expression.maximumKnots).map { Expression.Knot(Double($0), 0) }
        #expect(!Expression.input().interpolated(many).isValid(inputs: 1))
        let long = (0..<Expression.maximumOperations).reduce(Expression.input()) { sum, _ in
            sum + .constant(1)
        }
        #expect(!long.isValid(inputs: 1))
        let deep = (0..<Expression.maximumDepth).reduce(Expression.input()) { sum, _ in
            .constant(1) + sum
        }
        #expect(!deep.isValid(inputs: 1))
        #expect((Expression.constant(1e300) * .constant(1e300)).value([]) == nil)
    }
}
