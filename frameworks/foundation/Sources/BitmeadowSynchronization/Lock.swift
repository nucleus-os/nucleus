#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif os(Windows)
import WinSDK
#elseif arch(wasm32) && BITMEADOW_WASM_PTHREADS
import WasmLibc
#endif

/// A lock that guards one value, the way `Synchronization.Mutex` does, on
/// the platform lock the thread sanitizer understands.
///
/// `Mutex` on Linux acquires a contended lock in the standard library's
/// uninstrumented slow path, so the thread sanitizer reports every
/// contended section as a race. This lock is `pthread_mutex_t` on Linux and
/// Android and `os_unfair_lock` on Apple platforms, which the sanitizer
/// intercepts, so a race it reports under a `Lock` is a real one, and
/// `SRWLOCK` on Windows. The lock lives at a stable heap address, which
/// every one of these primitives requires. Collider declares the pthread
/// ABI alongside the shared Wasm runtime and atomics. The unshared
/// WASI control has one executor and rejects synchronous reentry
/// before projecting the value, even in optimized builds.
@safe package final class Lock<Value: ~Copyable> {
    #if arch(wasm32) && !BITMEADOW_WASM_PTHREADS
    private var occupied = false
    #elseif canImport(Darwin)
    private let primitive: UnsafeMutablePointer<os_unfair_lock>
    #elseif os(Windows)
    private let primitive: UnsafeMutablePointer<SRWLOCK>
    #else
    private let primitive: UnsafeMutablePointer<pthread_mutex_t>
    #endif
    private var value: Value

    /// Creates a lock guarding `initialValue`.
    package init(_ initialValue: consuming sending Value) {
        value = initialValue
        #if !arch(wasm32) || BITMEADOW_WASM_PTHREADS
        unsafe primitive = .allocate(capacity: 1)
        #if canImport(Darwin)
        unsafe primitive.initialize(to: os_unfair_lock())
        #elseif os(Windows)
        unsafe primitive.initialize(to: SRWLOCK())
        unsafe InitializeSRWLock(primitive)
        #else
        unsafe primitive.initialize(to: pthread_mutex_t())
        let status = unsafe pthread_mutex_init(primitive, nil)
        precondition(status == 0, "pthread_mutex_init failed: \(status)")
        #endif
        #endif
    }

    deinit {
        #if !arch(wasm32) || BITMEADOW_WASM_PTHREADS
        // An SRWLOCK needs no destruction.
        #if !canImport(Darwin) && !os(Windows)
        _ = unsafe pthread_mutex_destroy(primitive)
        #endif
        unsafe primitive.deinitialize(count: 1)
        unsafe primitive.deallocate()
        #endif
    }

    /// Runs `body` with exclusive access to the guarded value.
    package func withLock<Result: ~Copyable, E: Error>(
        _ body: (inout sending Value) throws(E) -> sending Result
    ) throws(E) -> sending Result {
        #if arch(wasm32) && !BITMEADOW_WASM_PTHREADS
        precondition(!occupied, "reentrant access to a single-owner value")
        occupied = true
        #elseif canImport(Darwin)
        unsafe os_unfair_lock_lock(primitive)
        #elseif os(Windows)
        unsafe AcquireSRWLockExclusive(primitive)
        #else
        let status = unsafe pthread_mutex_lock(primitive)
        precondition(status == 0, "pthread_mutex_lock failed: \(status)")
        #endif
        defer { release() }
        return try body(&value)
    }

    /// Attempts immediate access. A busy owner never runs the callback.
    package func withLockIfAvailable<Result, E: Error>(
        _ body: (inout sending Value) throws(E) -> sending Result
    ) throws(E) -> sending Result? {
        #if arch(wasm32) && !BITMEADOW_WASM_PTHREADS
        guard !occupied else { return nil }
        occupied = true
        #elseif canImport(Darwin)
        guard unsafe os_unfair_lock_trylock(primitive) else { return nil }
        #elseif os(Windows)
        guard unsafe TryAcquireSRWLockExclusive(primitive) != 0 else { return nil }
        #else
        let status = unsafe pthread_mutex_trylock(primitive)
        if status == EBUSY { return nil }
        precondition(status == 0, "pthread_mutex_trylock failed: \(status)")
        #endif
        defer { release() }
        return try body(&value)
    }

    private func release() {
        #if arch(wasm32) && !BITMEADOW_WASM_PTHREADS
        occupied = false
        #elseif canImport(Darwin)
        unsafe os_unfair_lock_unlock(primitive)
        #elseif os(Windows)
        unsafe ReleaseSRWLockExclusive(primitive)
        #else
        _ = unsafe pthread_mutex_unlock(primitive)
        #endif
    }
}

// Native primitives serialize access. Collider verifies unshared memory
// on the single-threaded Wasm target, where occupied guards nested calls.
extension Lock: @unchecked Sendable where Value: ~Copyable {}
