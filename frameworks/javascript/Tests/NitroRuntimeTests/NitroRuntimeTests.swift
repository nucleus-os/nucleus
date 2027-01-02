import Foundation
import NitroModules
import NitroRuntimeTestSupport
import Testing

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Nitro's core, as Collider builds it, in a Hermes runtime.
@Suite struct NitroRuntimeTests {
    private struct Thrown: Error, Equatable {
        let message: String
    }

    /// The completion value of `script` in a new runtime with Nitro installed.
    private func evaluate(_ script: String) throws -> String {
        var threw = false
        // The support library returns a NUL-terminated string the caller owns.
        let result = unsafe NitroRuntimeTestEvaluate(script, &threw)
        defer { unsafe free(result) }
        let text = unsafe String(cString: result)
        if threw { throw Thrown(message: text) }
        return text
    }

    @Test func installingNitroDefinesItsProxy() throws {
        #expect(try evaluate("typeof NitroModulesProxy") == "object")
        #expect(try evaluate("NitroModulesProxy.hasHybridClass('Missing')") == "false")
    }

    @Test func nativeArrayBufferHoldsTheRequestedBytes() throws {
        let script = """
            const buffer = NitroModulesProxy.createNativeArrayBuffer(16);
            new Uint8Array(buffer).fill(7);
            String(buffer.byteLength) + ':' + new Uint8Array(buffer)[15];
            """
        #expect(try evaluate(script) == "16:7")
    }

    @Test func promiseReactionsRunBeforeTheRuntimeEnds() throws {
        let script = """
            globalThis.order = [];
            Promise.resolve().then(() => order.push('reaction'));
            order.push('script');
            order;
            """
        // The completion value is the array, read after its reaction ran.
        #expect(try evaluate(script) == "script,reaction")
    }

    @Test func thrownErrorReachesTheCaller() {
        #expect(throws: Thrown(message: "no such class")) {
            try evaluate("throw new Error('no such class')")
        }
    }

    @Test func swiftJSONValueRoundTripsAnEncodedValue() throws {
        let value = ["width": 3, "height": 5]
        let json = try AnyJSON(encoding: value)
        let decoded: [String: Int] = try json.decode()
        #expect(decoded == value)
        #expect(json == AnyJSON(data: json.data))
    }
}
