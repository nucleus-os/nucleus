#ifndef BLOCKING_SYNCHRONIZATION_C_H
#define BLOCKING_SYNCHRONIZATION_C_H

#ifdef __cplusplus
extern "C" {
#endif

typedef struct bitmeadow_blocking_synchronization
    bitmeadow_blocking_synchronization;

bitmeadow_blocking_synchronization *
bitmeadow_blocking_synchronization_create(void);

int bitmeadow_blocking_synchronization_lock(
    bitmeadow_blocking_synchronization *synchronization);
int bitmeadow_blocking_synchronization_wait(
    bitmeadow_blocking_synchronization *synchronization);
int bitmeadow_blocking_synchronization_signal(
    bitmeadow_blocking_synchronization *synchronization);
int bitmeadow_blocking_synchronization_broadcast(
    bitmeadow_blocking_synchronization *synchronization);
int bitmeadow_blocking_synchronization_unlock(
    bitmeadow_blocking_synchronization *synchronization);

void bitmeadow_blocking_synchronization_destroy(
    bitmeadow_blocking_synchronization *synchronization);

#ifdef __cplusplus
}
#endif

#endif
