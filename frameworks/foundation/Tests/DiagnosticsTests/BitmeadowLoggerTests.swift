import BitmeadowDiagnostics
import BitmeadowSynchronization
import Testing

#if canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif canImport(Darwin)
import Darwin
#endif

@Test
func loggerFormatsAndRedirectsRecords() {
    var descriptors: [Int32] = [0, 0]
    #expect(unsafe pipe(&descriptors) == 0)
    defer {
        BitmeadowLogging.resetToStandardError()
        _ = close(descriptors[0])
        _ = close(descriptors[1])
    }

    BitmeadowLogging.redirect(toFileDescriptor: descriptors[1])
    let logger = BitmeadowLogger(subsystem: "test-subsystem")
    let messages = Lock<[String]>([])
    let first = BitmeadowLogging.install(maximumRecordBytes: 64) { line in
        messages.withLock { $0.append(line) }
    }
    logger.info("first")
    let second = BitmeadowLogging.install(maximumRecordBytes: 1) { line in
        messages.withLock { $0.append(line) }
    }
    first.cancel()
    logger.info("second")
    second.cancel()
    second.cancel()
    #expect(messages.withLock { $0 } == ["[bitmeadow][info][test-subsystem] first\n", "\n"])
    BitmeadowLogger(subsystem: "test-subsystem").warning("test message")
    BitmeadowLogging.resetToStandardError()

    var bytes = [UInt8](repeating: 0, count: 256)
    let count = bytes.withUnsafeMutableBytes {
        unsafe read(descriptors[0], $0.baseAddress, $0.count)
    }
    #expect(count > 0)
    let line = String(decoding: bytes.prefix(Int(count)), as: UTF8.self)
    #expect(line == "[bitmeadow][warning][test-subsystem] test message\n")
}

@Test
func nestedAccessDoesNotRunOrCorruptTheOwner() {
    let count = Lock(0)
    count.withLock { value in
        let nested: Void? = count.withLockIfAvailable { $0 += 100 }
        #expect(nested == nil)
        value += 1
    }
    #expect(count.withLockIfAvailable { $0 } == 1)
}
