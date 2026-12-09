#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif os(Windows)
import WinSDK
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
/// every one of these primitives requires.
@safe package final class Lock<Value: ~Copyable> {
    #if canImport(Darwin)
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
    }

    deinit {
        // An SRWLOCK needs no destruction.
        #if !canImport(Darwin) && !os(Windows)
        _ = unsafe pthread_mutex_destroy(primitive)
        #endif
        unsafe primitive.deinitialize(count: 1)
        unsafe primitive.deallocate()
    }

    /// Runs `body` with exclusive access to the guarded value.
    package func withLock<Result: ~Copyable, E: Error>(
        _ body: (inout sending Value) throws(E) -> sending Result
    ) throws(E) -> sending Result {
        #if canImport(Darwin)
        unsafe os_unfair_lock_lock(primitive)
        defer { unsafe os_unfair_lock_unlock(primitive) }
        #elseif os(Windows)
        unsafe AcquireSRWLockExclusive(primitive)
        defer { unsafe ReleaseSRWLockExclusive(primitive) }
        #else
        let status = unsafe pthread_mutex_lock(primitive)
        precondition(status == 0, "pthread_mutex_lock failed: \(status)")
        defer { _ = unsafe pthread_mutex_unlock(primitive) }
        #endif
        return try body(&value)
    }
}

extension Lock: @unchecked Sendable where Value: ~Copyable {}
