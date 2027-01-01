import BitmeadowInput
import Testing

struct PhysicalKeyTests {
    @Test func namedConstantsAreDistinct() {
        let named: [PhysicalKey] = [
            .escape, .return, .tab, .space, .delete, .forwardDelete, .insert,
            .leftArrow, .rightArrow, .upArrow, .downArrow,
            .home, .end, .pageUp, .pageDown,
            .letterA, .letterQ, .letterW, .letterZ,
            .digit0, .digit1, .digit9,
            .f1, .f12, .minus, .equal,
        ]
        #expect(Set(named).count == named.count, "two names must never share a value")
        #expect(!named.contains(.unknown))
    }

    @Test func digitHelperRejectsOutOfRange() {
        #expect(PhysicalKey.digit(0) == .digit0)
        #expect(PhysicalKey.digit(9) == .digit9)
        #expect(PhysicalKey.digit(10) == .unknown)
        #expect(PhysicalKey.digit(-1) == .unknown)
    }
}
