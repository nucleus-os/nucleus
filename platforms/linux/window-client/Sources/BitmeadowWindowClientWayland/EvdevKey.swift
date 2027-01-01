package import BitmeadowInput

extension PhysicalKey {
    package init(linuxEvdevCode code: UInt32) {
        self = PhysicalKey.linuxEvdevTable[code] ?? .unknown
    }

    private static let linuxEvdevTable: [UInt32: PhysicalKey] = [
        1: .escape, 14: .delete, 15: .tab, 28: .return, 96: .return, 57: .space,
        110: .insert, 111: .forwardDelete,
        102: .home, 103: .upArrow, 104: .pageUp, 105: .leftArrow,
        106: .rightArrow, 107: .end, 108: .downArrow, 109: .pageDown,
        2: .digit1, 3: .digit2, 4: .digit3, 5: .digit4, 6: .digit5,
        7: .digit6, 8: .digit7, 9: .digit8, 10: .digit9, 11: .digit0,
        12: .minus, 13: .equal, 26: .leftBracket, 27: .rightBracket,
        43: .backslash, 39: .semicolon, 40: .quote, 41: .grave,
        51: .comma, 52: .period, 53: .slash,
        16: .letterQ, 17: .letterW, 18: .letterE, 19: .letterR, 20: .letterT,
        21: .letterY, 22: .letterU, 23: .letterI, 24: .letterO, 25: .letterP,
        30: .letterA, 31: .letterS, 32: .letterD, 33: .letterF, 34: .letterG,
        35: .letterH, 36: .letterJ, 37: .letterK, 38: .letterL,
        44: .letterZ, 45: .letterX, 46: .letterC, 47: .letterV, 48: .letterB,
        49: .letterN, 50: .letterM,
        59: .f1, 60: .f2, 61: .f3, 62: .f4, 63: .f5, 64: .f6,
        65: .f7, 66: .f8, 67: .f9, 68: .f10, 87: .f11, 88: .f12,
    ]
}
