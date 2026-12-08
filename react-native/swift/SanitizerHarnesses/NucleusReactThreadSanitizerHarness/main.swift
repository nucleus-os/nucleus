import Foundation  // FileHandle and NSString support the subprocess sanitizer harness.
import Glibc
import NucleusReactRuntimeCxx

private enum HarnessFailure: Error {
    case process(String)
}

/// Drives a runtime across its threads under ThreadSanitizer: the main actor
/// queues calls and input, a detached task emits device events, the timer
/// thread fires timers, and the JavaScript thread runs them all.
@main
enum NucleusReactThreadSanitizerHarness {
    @MainActor
    static func main() async {
        do {
            let bytecode = try makeBytecode()
            defer {
                try? FileManager.default.removeItem(
                    at: URL(fileURLWithPath: bytecode)
                        .deletingLastPathComponent())
            }
            let host = try RuntimeHost()
            _ = try await host.evaluateBytecode(at: bytecode).value
            let emitter = Task.detached { [host] in
                for index in 0..<200 {
                    await host.emitDeviceEvent(name: "probe", payloadJson: "\(index)")
                }
            }
            let deadline = ContinuousClock.now + .seconds(5)
            var fired = ""
            while fired != "true", ContinuousClock.now < deadline {
                fired = try await host.evaluateJavaScriptForString(
                    "String(globalThis.timerFired === true)", sourceUrl: "probe.js"
                ).value
                try await Task.sleep(for: .milliseconds(1))
            }
            await emitter.value
            guard fired == "true" else { exit(3) }
            exit(0)
        } catch {
            FileHandle.standardError.write(
                Data("RN TSan harness error: \(error)\n".utf8))
            exit(4)
        }
    }

    private static func makeBytecode() throws -> String {
        let environment = ProcessInfo.processInfo.environment
        guard let nativeSDKRoot = environment["NUCLEUS_NATIVE_SDK_ROOT"],
            !nativeSDKRoot.isEmpty
        else {
            throw HarnessFailure.process(
                "NUCLEUS_NATIVE_SDK_ROOT is required to locate hermesc")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "nucleus-rn-tsan-\(getpid())",
                isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
        let source = directory.appendingPathComponent("probe.js")
        let bytecode = directory.appendingPathComponent("probe.hbc")
        try "setTimeout(function () { globalThis.timerFired = true; }, 1);\n"
            .write(to: source, atomically: true, encoding: .utf8)

        let hermesc = nativeSDKRoot + "/rn/lib/rn/hermes/bin/hermesc"
        let result = try spawn(
            executable: hermesc,
            arguments: [
                "-emit-binary",
                "-out", bytecode.path,
                source.path,
            ],
            environment: environment)
        guard result.status == 0 else {
            throw HarnessFailure.process(
                "hermesc exited with \(result.status)")
        }
        return bytecode.path
    }

    private static func spawn(
        executable: String,
        arguments: [String],
        environment: [String: String],
        captureOutput: Bool = false
    ) throws -> (status: Int32, output: String) {
        var actions = unsafe posix_spawn_file_actions_t()
        guard unsafe posix_spawn_file_actions_init(&actions) == 0 else {
            throw HarnessFailure.process("posix_spawn actions init failed")
        }
        defer { unsafe posix_spawn_file_actions_destroy(&actions) }

        var descriptors = [Int32](repeating: -1, count: 2)
        if captureOutput {
            guard
                descriptors.withUnsafeMutableBufferPointer({
                    unsafe pipe($0.baseAddress!)
                }) == 0,
                unsafe posix_spawn_file_actions_adddup2(
                    &actions, descriptors[1], STDOUT_FILENO) == 0,
                unsafe posix_spawn_file_actions_addclose(
                    &actions, descriptors[0]) == 0,
                unsafe posix_spawn_file_actions_addclose(
                    &actions, descriptors[1]) == 0
            else {
                throw HarnessFailure.process("output pipe setup failed")
            }
        }

        let argv =
            unsafe ([executable] + arguments).map {
                $0.withCString { unsafe strdup($0) }
            } + [nil]
        let environmentPointers =
            unsafe environment
            .map { "\($0.key)=\($0.value)" }
            .sorted()
            .map { value in
                value.withCString { unsafe strdup($0) }
            } + [nil]
        defer {
            for unsafe pointer in unsafe argv {
                if let pointer = unsafe pointer {
                    unsafe free(UnsafeMutableRawPointer(pointer))
                }
            }
            for unsafe pointer in unsafe environmentPointers {
                if let pointer = unsafe pointer {
                    unsafe free(UnsafeMutableRawPointer(pointer))
                }
            }
        }

        var processID = pid_t()
        let launchStatus = argv.withUnsafeBufferPointer { arguments in
            environmentPointers.withUnsafeBufferPointer { environment in
                unsafe posix_spawn(
                    &processID,
                    executable,
                    &actions,
                    nil,
                    UnsafeMutablePointer(
                        mutating: arguments.baseAddress!),
                    UnsafeMutablePointer(
                        mutating: environment.baseAddress!))
            }
        }
        guard launchStatus == 0 else {
            throw HarnessFailure.process(
                "could not launch \(executable): \(launchStatus)")
        }

        let output: String
        if captureOutput {
            close(descriptors[1])
            let handle = FileHandle(
                fileDescriptor: descriptors[0],
                closeOnDealloc: true)
            let data = handle.readDataToEndOfFile()
            try? handle.close()
            output = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            output = ""
        }

        var waitStatus: Int32 = 0
        while unsafe waitpid(processID, &waitStatus, 0) == -1 {
            guard errno == EINTR else {
                throw HarnessFailure.process("waitpid failed: \(errno)")
            }
        }
        let signal = waitStatus & 0x7f
        return (
            signal == 0 ? (waitStatus >> 8) & 0xff : 128 + signal,
            output
        )
    }
}
