#if os(macOS)
import BitmeadowUI

extension MacInputTranslation {
    static func physicalKey(_ code: UInt16) -> PhysicalKey {
        macVirtualKeyTable[code] ?? .unknown
    }

    private static let macVirtualKeyTable: [UInt16: PhysicalKey] = [
        0x35: .escape, 0x33: .delete, 0x30: .tab, 0x24: .return, 0x4C: .return,
        0x31: .space, 0x72: .insert, 0x75: .forwardDelete,

        0x73: .home, 0x7E: .upArrow, 0x74: .pageUp, 0x7B: .leftArrow,
        0x7C: .rightArrow, 0x77: .end, 0x7D: .downArrow, 0x79: .pageDown,

        0x12: .digit1, 0x13: .digit2, 0x14: .digit3, 0x15: .digit4, 0x17: .digit5,
        0x16: .digit6, 0x1A: .digit7, 0x1C: .digit8, 0x19: .digit9, 0x1D: .digit0,

        0x1B: .minus, 0x18: .equal, 0x21: .leftBracket, 0x1E: .rightBracket,
        0x2A: .backslash, 0x29: .semicolon, 0x27: .quote, 0x32: .grave,
        0x2B: .comma, 0x2F: .period, 0x2C: .slash,

        0x0C: .letterQ, 0x0D: .letterW, 0x0E: .letterE, 0x0F: .letterR, 0x11: .letterT,
        0x10: .letterY, 0x20: .letterU, 0x22: .letterI, 0x1F: .letterO, 0x23: .letterP,
        0x00: .letterA, 0x01: .letterS, 0x02: .letterD, 0x03: .letterF, 0x05: .letterG,
        0x04: .letterH, 0x26: .letterJ, 0x28: .letterK, 0x25: .letterL,
        0x06: .letterZ, 0x07: .letterX, 0x08: .letterC, 0x09: .letterV, 0x0B: .letterB,
        0x2D: .letterN, 0x2E: .letterM,

        0x7A: .f1, 0x78: .f2, 0x63: .f3, 0x76: .f4, 0x60: .f5, 0x61: .f6,
        0x62: .f7, 0x64: .f8, 0x65: .f9, 0x6D: .f10, 0x67: .f11, 0x6F: .f12,
    ]
}
#endif
