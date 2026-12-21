#include "nucleus_android_jni.h"

#if defined(__ANDROID__)

#include <jni.h>
#include <android/native_window.h>
#include <android/native_window_jni.h>
#include <android/asset_manager.h>
#include <android/asset_manager_jni.h>
#include <android/log.h>
#include <android/trace.h>
#include <sys/syscall.h>
#include <unistd.h>
#include <android/looper.h>

// libdispatch owns and drains this descriptor, as on the Linux reactor.
extern int _dispatch_get_main_queue_handle_4CF(void);
extern void _dispatch_main_queue_callback_4CF(void *);

static int drain_main_queue(int fd, int events, void *context) {
    if (!(events & ALOOPER_EVENT_INPUT)) return 0;
    _dispatch_main_queue_callback_4CF(NULL);
    return 1;
}

int nucleus_android_install_main_queue(void) {
    if (gettid() != getpid()) return 0;
    ALooper *looper = ALooper_forThread();
    if (!looper) return 0;
    int fd = _dispatch_get_main_queue_handle_4CF();
    return ALooper_addFd(looper, fd, ALOOPER_POLL_CALLBACK, ALOOPER_EVENT_INPUT,
                         drain_main_queue, NULL);
}

const char *nucleus_jni_get_string_utf_chars(void *env, void *value) {
    JNIEnv *e = (JNIEnv *)env;
    if (e == 0 || value == 0) {
        return 0;
    }
    return (*e)->GetStringUTFChars(e, (jstring)value, 0);
}

void nucleus_jni_release_string_utf_chars(void *env, void *value, const char *chars) {
    JNIEnv *e = (JNIEnv *)env;
    if (e == 0 || value == 0 || chars == 0) {
        return;
    }
    (*e)->ReleaseStringUTFChars(e, (jstring)value, chars);
}

void *nucleus_android_window_from_surface(void *env, void *surface) {
    if (env == 0 || surface == 0) {
        return 0;
    }
    return ANativeWindow_fromSurface((JNIEnv *)env, (jobject)surface);
}

void nucleus_android_window_acquire(void *window) {
    if (window) {
        ANativeWindow_acquire((ANativeWindow *)window);
    }
}

void nucleus_android_window_release(void *window) {
    if (window) {
        ANativeWindow_release((ANativeWindow *)window);
    }
}

int32_t nucleus_android_window_get_width(void *window) {
    return ANativeWindow_getWidth((ANativeWindow *)window);
}

int32_t nucleus_android_window_get_height(void *window) {
    return ANativeWindow_getHeight((ANativeWindow *)window);
}

int32_t nucleus_android_window_get_format(void *window) {
    return ANativeWindow_getFormat((ANativeWindow *)window);
}

int64_t nucleus_android_current_thread_id(void) {
    return (int64_t)syscall(__NR_gettid);
}

int32_t nucleus_android_trace_enabled(void) {
    return ATrace_isEnabled();
}

void nucleus_android_trace_gpu_ns(uint64_t elapsed) {
    ATrace_setCounter("Nucleus.gpu_ns", (int64_t)elapsed);
}

void nucleus_android_validation_log(const char *message) {
    __android_log_write(ANDROID_LOG_INFO, "NucleusVulkan", message);
}

void nucleus_android_validation_report(int64_t errors, int64_t warnings) {
    __android_log_print(ANDROID_LOG_INFO, "NucleusSmoke",
                        "validation errors=%lld warnings=%lld",
                        (long long)errors, (long long)warnings);
}

void nucleus_android_log_thread_violation(const char *operation) {
    __android_log_print(
        ANDROID_LOG_ERROR,
        "NucleusAndroid",
        "owner-thread violation in %s",
        operation ? operation : "<unknown>");
}

void *nucleus_android_asset_manager_from_java(void *env, void *asset_manager) {
    if (env == 0 || asset_manager == 0) {
        return 0;
    }
    return AAssetManager_fromJava((JNIEnv *)env, (jobject)asset_manager);
}

void *nucleus_android_asset_open(void *manager, const char *filename, int32_t mode) {
    return AAssetManager_open((AAssetManager *)manager, filename, mode);
}

void nucleus_android_asset_close(void *asset) {
    if (asset) {
        AAsset_close((AAsset *)asset);
    }
}

int64_t nucleus_android_asset_get_length64(void *asset) {
    return AAsset_getLength64((AAsset *)asset);
}

int32_t nucleus_android_asset_read(void *asset, void *buffer, size_t count) {
    return AAsset_read((AAsset *)asset, buffer, count);
}

#endif
