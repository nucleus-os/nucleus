/// A command's arguments: the JSON array React Native's view commands pass.
package struct ReactCommandArguments: Sendable, Equatable {
    package enum Value: Sendable, Equatable {
        case number(Double)
        case bool(Bool)
        case string(String)
        case null
        case array([Value])
        case object([String: Value])

        /// The number this value is, if it is one.
        package var numberValue: Double? {
            if case .number(let value) = self { value } else { nil }
        }

        /// The member `key` names, if this is an object that has it.
        package subscript(key: String) -> Value? {
            if case .object(let members) = self { members[key] } else { nil }
        }
    }

    package let values: [Value]

    /// The arguments in `json`; none when it is not such an array.
    package init(json: String) {
        var parser = Parser(Array(json.unicodeScalars))
        values = parser.array() ?? []
    }

    package func number(at index: Int) -> Double? {
        guard index < values.count, case .number(let value) = values[index] else { return nil }
        return value
    }

    package func bool(at index: Int) -> Bool? {
        guard index < values.count, case .bool(let value) = values[index] else { return nil }
        return value
    }

    package func string(at index: Int) -> String? {
        guard index < values.count, case .string(let value) = values[index] else { return nil }
        return value
    }

    package func array(at index: Int) -> [Value]? {
        guard index < values.count, case .array(let value) = values[index] else { return nil }
        return value
    }

    private struct Parser {
        let scalars: [Unicode.Scalar]
        var index = 0

        init(_ scalars: [Unicode.Scalar]) { self.scalars = scalars }

        /// The whole input as one array.
        mutating func array() -> [Value]? {
            skipSpace()
            guard index < scalars.count, scalars[index] == "[", let values = elements() else {
                return nil
            }
            skipSpace()
            return index == scalars.count ? values : nil
        }

        private mutating func elements() -> [Value]? {
            guard take("[") else { return nil }
            var values: [Value] = []
            skipSpace()
            if take("]") { return values }
            while true {
                guard let value = value() else { return nil }
                values.append(value)
                skipSpace()
                if take("]") { return values }
                guard take(",") else { return nil }
            }
        }

        private mutating func members() -> [String: Value]? {
            guard take("{") else { return nil }
            var members: [String: Value] = [:]
            skipSpace()
            if take("}") { return members }
            while true {
                skipSpace()
                guard index < scalars.count, scalars[index] == "\"", let key = string() else {
                    return nil
                }
                skipSpace()
                guard take(":"), let value = value() else { return nil }
                members[key] = value
                skipSpace()
                if take("}") { return members }
                guard take(",") else { return nil }
            }
        }

        private mutating func value() -> Value? {
            skipSpace()
            guard index < scalars.count else { return nil }
            switch scalars[index] {
            case "\"": return string().map(Value.string)
            case "t": return word("true") ? .bool(true) : nil
            case "f": return word("false") ? .bool(false) : nil
            case "n": return word("null") ? .null : nil
            case "[": return elements().map(Value.array)
            case "{": return members().map(Value.object)
            default: return number().map(Value.number)
            }
        }

        private mutating func number() -> Double? {
            let start = index
            while index < scalars.count, "+-0123456789.eE".unicodeScalars.contains(scalars[index]) {
                index += 1
            }
            var text = ""
            text.unicodeScalars.append(contentsOf: scalars[start..<index])
            return Double(text)
        }

        private mutating func string() -> String? {
            index += 1
            var result = ""
            while index < scalars.count {
                let scalar = scalars[index]
                index += 1
                switch scalar {
                case "\"":
                    return result
                case "\\":
                    guard index < scalars.count else { return nil }
                    let escape = scalars[index]
                    index += 1
                    switch escape {
                    case "\"", "\\", "/": result.unicodeScalars.append(escape)
                    case "b": result.unicodeScalars.append("\u{8}")
                    case "f": result.unicodeScalars.append("\u{C}")
                    case "n": result.unicodeScalars.append("\n")
                    case "r": result.unicodeScalars.append("\r")
                    case "t": result.unicodeScalars.append("\t")
                    case "u":
                        guard let unit = hexUnit() else { return nil }
                        if UTF16.isLeadSurrogate(unit) {
                            guard take("\\"), take("u"), let trail = hexUnit(),
                                UTF16.isTrailSurrogate(trail)
                            else { return nil }
                            result += String(decoding: [unit, trail], as: UTF16.self)
                        } else {
                            result += String(decoding: [unit], as: UTF16.self)
                        }
                    default: return nil
                    }
                default:
                    result.unicodeScalars.append(scalar)
                }
            }
            return nil
        }

        private mutating func hexUnit() -> UInt16? {
            guard index + 4 <= scalars.count else { return nil }
            var text = ""
            text.unicodeScalars.append(contentsOf: scalars[index..<(index + 4)])
            index += 4
            return UInt16(text, radix: 16)
        }

        private mutating func word(_ word: String) -> Bool {
            let expected = Array(word.unicodeScalars)
            guard index + expected.count <= scalars.count,
                Array(scalars[index..<(index + expected.count)]) == expected
            else { return false }
            index += expected.count
            return true
        }

        private mutating func take(_ scalar: Unicode.Scalar) -> Bool {
            guard index < scalars.count, scalars[index] == scalar else { return false }
            index += 1
            return true
        }

        private mutating func skipSpace() {
            while index < scalars.count, " \n\r\t".unicodeScalars.contains(scalars[index]) {
                index += 1
            }
        }
    }
}
