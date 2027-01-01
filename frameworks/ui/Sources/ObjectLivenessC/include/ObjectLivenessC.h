#ifndef OBJECT_LIVENESS_C_H
#define OBJECT_LIVENESS_C_H

#ifdef __cplusplus
extern "C" {
#endif

// The Swift runtime exports this C function on every supported platform.
// Swift source may not declare runtime symbols itself.
void *_Nullable swift_tryRetain(void *_Nonnull object);

/// Retain a native Swift object, or return null without retaining it when
/// its final release has begun. The caller keeps the memory valid.
static inline void *_Nullable bitmeadow_try_retain(void *_Nonnull object) {
    return swift_tryRetain(object);
}

#ifdef __cplusplus
}
#endif

#endif
