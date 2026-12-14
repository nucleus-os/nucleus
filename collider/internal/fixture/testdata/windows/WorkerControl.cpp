#include <cstdio>
#include <windows.h>
#ifdef USE_DISPATCH
#include <dispatch/dispatch.h>
#endif

static void increment(void *context) {
  InterlockedIncrement(static_cast<volatile LONG *>(context));
}

#ifndef USE_DISPATCH
static void CALLBACK worker(PTP_CALLBACK_INSTANCE, void *context, PTP_WORK) {
  increment(context);
}
#endif

int main() {
  setvbuf(stdout, nullptr, _IONBF, 0);
  LONG count = 0;
  std::puts("Worker control started");
#ifdef USE_DISPATCH
  auto queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
  auto group = dispatch_group_create();
  if (!queue || !group)
    return 1;
  for (int i = 0; i < 32; ++i)
    dispatch_group_async_f(group, queue, &count, increment);
  if (dispatch_group_wait(group,
                          dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)))
    return 2;
  dispatch_release(group);
#else
  auto work = CreateThreadpoolWork(worker, &count, nullptr);
  if (!work)
    return 1;
  for (int i = 0; i < 32; ++i)
    SubmitThreadpoolWork(work);
  WaitForThreadpoolWorkCallbacks(work, FALSE);
  CloseThreadpoolWork(work);
#endif
  if (count != 32)
    return 3;
  std::puts("32 callbacks completed");
  return 0;
}
