#include "BlockingSynchronizationC.h"

#include <errno.h>
#include <stdlib.h>

#ifdef _WIN32
#include <windows.h>

struct bitmeadow_blocking_synchronization {
    SRWLOCK mutex;
    CONDITION_VARIABLE condition;
};
#else
#include <pthread.h>

struct bitmeadow_blocking_synchronization {
    pthread_mutex_t mutex;
    pthread_cond_t condition;
};
#endif

bitmeadow_blocking_synchronization *
bitmeadow_blocking_synchronization_create(void) {
    bitmeadow_blocking_synchronization *synchronization =
        calloc(1, sizeof(*synchronization));
    if (synchronization == NULL) {
        return NULL;
    }

#ifdef _WIN32
    InitializeSRWLock(&synchronization->mutex);
    InitializeConditionVariable(&synchronization->condition);
#else
    int result = pthread_mutex_init(&synchronization->mutex, NULL);
    if (result != 0) {
        errno = result;
        free(synchronization);
        return NULL;
    }

    result = pthread_cond_init(&synchronization->condition, NULL);
    if (result != 0) {
        errno = result;
        (void)pthread_mutex_destroy(&synchronization->mutex);
        free(synchronization);
        return NULL;
    }
#endif
    return synchronization;
}

int bitmeadow_blocking_synchronization_lock(
    bitmeadow_blocking_synchronization *synchronization
) {
    if (synchronization == NULL) {
        return EINVAL;
    }
#ifdef _WIN32
    AcquireSRWLockExclusive(&synchronization->mutex);
    return 0;
#else
    return pthread_mutex_lock(&synchronization->mutex);
#endif
}

int bitmeadow_blocking_synchronization_wait(
    bitmeadow_blocking_synchronization *synchronization
) {
    if (synchronization == NULL) {
        return EINVAL;
    }
#ifdef _WIN32
    return SleepConditionVariableSRW(&synchronization->condition,
        &synchronization->mutex, INFINITE, 0) ? 0 : (int)GetLastError();
#else
    return pthread_cond_wait(
        &synchronization->condition,
        &synchronization->mutex);
#endif
}

int bitmeadow_blocking_synchronization_signal(
    bitmeadow_blocking_synchronization *synchronization
) {
    if (synchronization == NULL) {
        return EINVAL;
    }
#ifdef _WIN32
    WakeConditionVariable(&synchronization->condition);
    return 0;
#else
    return pthread_cond_signal(&synchronization->condition);
#endif
}

int bitmeadow_blocking_synchronization_broadcast(
    bitmeadow_blocking_synchronization *synchronization
) {
    if (synchronization == NULL) {
        return EINVAL;
    }
#ifdef _WIN32
    WakeAllConditionVariable(&synchronization->condition);
    return 0;
#else
    return pthread_cond_broadcast(&synchronization->condition);
#endif
}

int bitmeadow_blocking_synchronization_unlock(
    bitmeadow_blocking_synchronization *synchronization
) {
    if (synchronization == NULL) {
        return EINVAL;
    }
#ifdef _WIN32
    ReleaseSRWLockExclusive(&synchronization->mutex);
    return 0;
#else
    return pthread_mutex_unlock(&synchronization->mutex);
#endif
}

void bitmeadow_blocking_synchronization_destroy(
    bitmeadow_blocking_synchronization *synchronization
) {
    if (synchronization == NULL) {
        return;
    }
#ifndef _WIN32
    (void)pthread_cond_destroy(&synchronization->condition);
    (void)pthread_mutex_destroy(&synchronization->mutex);
#endif
    free(synchronization);
}
