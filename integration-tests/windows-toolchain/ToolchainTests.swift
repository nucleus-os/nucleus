import CxxStdlib
import Foundation
import Testing
import Text
import WinSDK

@Test func swiftCallsCxx() {
    #expect(String(joined(words())) == "swift and c++")
}

@Test func cxxCallsSwift() {
    var numbers = Numbers()
    for number in 1...10 {
        numbers.push_back(CInt(number))
    }
    #expect(tallied(numbers) == 55)
}

@Test func foundationEncodes() throws {
    let encoded = try JSONEncoder().encode(["answer": 42])
    #expect(String(decoding: encoded, as: UTF8.self) == #"{"answer":42}"#)
}

@Test func tasksFinish() async {
    let total = await withTaskGroup(of: Int.self) { group in
        for number in 1...100 {
            group.addTask { number }
        }
        return await group.reduce(0, +)
    }
    #expect(total == 5050)
}

@Test func theActionReachesNothingItDoesNotDeclare() {
    // Windows keeps this file on every machine, and no container reads it.
    let undeclared = #"C:\Users\Default\NTUSER.DAT"#.withCString(encodedAs: UTF16.self) {
        CreateFileW($0, GENERIC_READ, DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING), 0, nil)
    }
    let reason = GetLastError()
    #expect(undeclared == INVALID_HANDLE_VALUE)
    #expect(reason == DWORD(ERROR_ACCESS_DENIED))
}

// The fixture runs under the checks the role's tests run under, which stop
// the program at the first mistake they see. A test that makes one expects
// that.

@Test func theStandardLibraryChecksAnIndex() async {
    let stopped = await #expect(processExitsWith: .failure) {
        var numbers = Numbers()
        numbers.push_back(1)
        _ = element(numbers, 1)
    }
    // The checks end the program as a security failure does, at once.
    #expect(stopped?.exitStatus == .exitCode(Int32(bitPattern: 0xC000_0409)))
}

@main struct Runner {
    static func main() async {
        await Testing.__swiftPMEntryPoint() as Never
    }
}
