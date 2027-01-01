import Foundation
import BitmeadowInput

@main
struct AsyncInput {
    static func main() async throws {
        let data = Data("100".utf8)
        let key = try JSONDecoder().decode(UInt32.self, from: data)
        precondition(PhysicalKey(rawValue: key) == .letterA)
        try FileHandle.standardOutput.write(contentsOf: Data("Foundation JSON ok\n".utf8))
        let value = try await Task.detached {
            try FileHandle.standardOutput.write(contentsOf: Data("Detached task started\n".utf8))
            return try JSONDecoder().decode(UInt32.self, from: data)
        }.value
        precondition(PhysicalKey(rawValue: value) == .letterA)
        try FileHandle.standardOutput.write(contentsOf: Data("Foundation async ok\n".utf8))
    }
}
