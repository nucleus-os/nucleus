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

    /// The completion value of `script` in a new runtime whose registry holds
    /// `classes` beside Nitro's own.
    private func evaluate(
        _ script: String, classes: NitroRuntimeTestClasses = NitroRuntimeTestClassesNone
    ) throws -> String {
        var threw = false
        // The support library returns a NUL-terminated string the caller owns.
        let result = unsafe NitroRuntimeTestEvaluate(script, classes, &threw)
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

    @Test func aRegisteredClassIsCreatedByName() throws {
        let script = """
            const Vault = NitroModulesProxy.getHybridClass('test.Vault');
            new Vault().issue(3).value;
            """
        #expect(try evaluate(script, classes: NitroRuntimeTestClassesRegistered) == "3")
    }

    @Test func aRegistryHoldsOnlyWhatItsHostRegistered() throws {
        let names = "NitroModulesProxy.getAllHybridClassNames().sort().join()"
        #expect(try evaluate(names) == "HybridObject,NitroModulesProxy")
        #expect(
            try evaluate(names, classes: NitroRuntimeTestClassesRegistered)
                == "HybridObject,NitroModulesProxy,test.Receipt,test.Vault")
        #expect(
            try evaluate(names, classes: NitroRuntimeTestClassesTransferable)
                == "HybridObject,NitroModulesProxy")
    }

    @Test func anOmittedClassFailsItsLookupAsAnUnknownNameDoes() throws {
        // Another runtime of the process registers the class, and this one's
        // registry leaves it out.
        let message = { (name: String) in
            "try { NitroModulesProxy.getHybridClass('\(name)') } catch (error) { error.message }"
        }
        let omitted = try evaluate(message("test.Vault"))
        let unknown = try evaluate(message("test.Unknown"))
        #expect(omitted.contains("\"test.Vault\" is not registered"))
        #expect(omitted == unknown.replacing("test.Unknown", with: "test.Vault"))
        #expect(try evaluate("NitroModulesProxy.hasHybridClass('test.Vault')") == "false")
    }

    @Test func anotherRuntimesObjectIsRejectedWhileItsCreatorHoldsIt() {
        let rejected = Thrown(
            message: "HybridClass \"Receipt\" is not available in this Runtime. "
                + "Its registry neither registers the class nor allows its transfer.")
        #expect(throws: rejected) { try evaluate("receiveReceipt().value") }
        // Asking again meets the same refusal: the first left nothing behind.
        #expect(throws: rejected) {
            try evaluate("try { receiveReceipt() } catch (error) {}; receiveReceipt().value")
        }
    }

    @Test func anObjectOfAClassAllowedForTransferWorksWithoutItsName() throws {
        let script = """
            const receipt = receiveReceipt();
            [receipt.value, receipt === receiveReceipt(), NitroModulesProxy.hasHybridClass('test.Receipt')].join();
            """
        #expect(
            try evaluate(script, classes: NitroRuntimeTestClassesTransferable) == "7,true,false")
        #expect(
            try evaluate("receiveReceipt().value", classes: NitroRuntimeTestClassesRegistered)
                == "7")
    }

    @Test func swiftJSONValueRoundTripsAnEncodedValue() throws {
        let value = ["width": 3, "height": 5]
        let json = try AnyJSON(encoding: value)
        let decoded: [String: Int] = try json.decode()
        #expect(decoded == value)
        #expect(json == AnyJSON(data: json.data))
    }
}
