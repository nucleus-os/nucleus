package cloud.bitmeadow.android

/** Loads the application library and describes native errors and render status. */
object Bitmeadow {
    const val ERROR_NONE: Int = 0
    const val ERROR_INVALID_HANDLE: Int = 1
    const val ERROR_ALLOCATION_FAILED: Int = 2
    const val ERROR_REGISTRY_FAILED: Int = 3
    const val ERROR_SURFACE_NULL: Int = 4
    const val ERROR_SURFACE_ACQUIRE_FAILED: Int = 5
    const val ERROR_NO_SURFACE: Int = 6
    const val ERROR_NOT_STARTED: Int = 7
    const val ERROR_CONTEXT_NULL: Int = 8
    const val ERROR_ASSET_MANAGER_FAILED: Int = 9
    const val ERROR_ASSET_OPEN_FAILED: Int = 10
    const val ERROR_ASSET_READ_FAILED: Int = 11
    const val ERROR_ASSET_PATH_REJECTED: Int = 12
    const val ERROR_RUNTIME_NOT_ATTACHED: Int = 13
    const val ERROR_RENDER_NOT_STARTED: Int = 14
    const val ERROR_OWNER_THREAD_VIOLATION: Int = 15
    /** The linked application failed to start on this host. */
    const val ERROR_APPLICATION_LAUNCH_FAILED: Int = 16

    const val RENDER_STATUS_NONE: Int = 0
    const val RENDER_STATUS_POSTED: Int = 1
    const val RENDER_STATUS_NO_SURFACE: Int = 2
    const val RENDER_STATUS_INVALID_SURFACE: Int = 3
    /** The presentation surface was recreated. */
    const val RENDER_STATUS_RECREATED: Int = 4
    /** No swapchain image could be acquired. */
    const val RENDER_STATUS_ACQUIRE_FAILED: Int = 5
    /** Rendering the acquired image failed. */
    const val RENDER_STATUS_RENDER_FAILED: Int = 6
    /** Presenting the rendered image failed. */
    const val RENDER_STATUS_PRESENT_FAILED: Int = 7

    init {
        System.loadLibrary("c++_shared")
        System.loadLibrary("bitmeadow-android")
    }

    /**
     * Force this object's static initializer to run, which loads `libc++_shared.so`
     * then `libbitmeadow-android.so` (whose libSwiftJava dependency the dynamic linker
     * resolves alongside the shared Swift libraries in the app). Call
     * this before the first [AndroidHost] is constructed so `libc++_shared` is loaded first; `const`
     * references do not trigger the initializer, so an explicit call is needed.
     */
    @JvmStatic
    fun ensureLoaded() {
    }

    @JvmStatic
    fun describeError(code: Int): String = when (code) {
        ERROR_NONE -> "no error"
        ERROR_INVALID_HANDLE -> "invalid native host handle"
        ERROR_ALLOCATION_FAILED -> "native host allocation failed"
        ERROR_REGISTRY_FAILED -> "native host registry update failed"
        ERROR_SURFACE_NULL -> "surface was null"
        ERROR_SURFACE_ACQUIRE_FAILED -> "ANativeWindow_fromSurface failed"
        ERROR_NO_SURFACE -> "no surface is attached"
        ERROR_NOT_STARTED -> "native host is not started"
        ERROR_CONTEXT_NULL -> "Android context data was null"
        ERROR_ASSET_MANAGER_FAILED -> "AAssetManager_fromJava failed"
        ERROR_ASSET_OPEN_FAILED -> "asset open failed"
        ERROR_ASSET_READ_FAILED -> "asset read failed"
        ERROR_ASSET_PATH_REJECTED -> "asset path was rejected"
        ERROR_RUNTIME_NOT_ATTACHED -> "runtime is not attached"
        ERROR_RENDER_NOT_STARTED -> "renderer is not started"
        ERROR_OWNER_THREAD_VIOLATION -> "native host owner-thread violation"
        ERROR_APPLICATION_LAUNCH_FAILED -> "application launch failed"
        else -> "unknown native error $code"
    }
}
