import BitmeadowInput

#if arch(wasm32)
precondition(Int.bitWidth == 32)
precondition(Int(exactly: UInt32.max) == nil)
#endif

let digits: [PhysicalKey] = [
    .digit0, .digit1, .digit2, .digit3, .digit4, .digit5, .digit6, .digit7, .digit8, .digit9,
]
for (index, key) in digits.enumerated() {
    precondition(PhysicalKey.digit(index) == key && key != .unknown)
    print(index, key.rawValue)
}
for value in [Int.min, -1, 10, Int.max] {
    precondition(PhysicalKey.digit(value) == .unknown)
}

// Composed text travels independently of the physical position.
let events: [(PhysicalKey, String)] = [(.letterA, "a"), (.letterA, "é"), (.unknown, "日本語")]
for (key, text) in events {
    print(key.rawValue, text)
}
