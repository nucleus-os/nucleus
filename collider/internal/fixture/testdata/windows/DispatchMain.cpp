#include <cstdio>
#include <cstdlib>
#include <Windows.h>
#include <dispatch/dispatch.h>

static DWORD owner;

// Only the main queue touches the counter. Enqueue from inside each drain
// to exercise the next wakeup even when the event has already been consumed.
static void resume(void *) {
  dispatch_assert_queue(dispatch_get_main_queue());
  if (GetCurrentThreadId() != owner) {
    std::puts("Main queue changed threads");
    std::exit(1);
  }
  static unsigned count = 0;
  if (++count < 32) {
    dispatch_async_f(dispatch_get_main_queue(), nullptr, resume);
    return;
  }
  std::puts("Main queue resumed");
  std::exit(0);
}

static void worker(void *) {
  std::puts("Worker running");
  dispatch_async_f(dispatch_get_main_queue(), nullptr, resume);
}

int main() {
  setvbuf(stdout, nullptr, _IONBF, 0);
  owner = GetCurrentThreadId();
  std::puts("Main queue started");
  // Match an async entry point's first suspension without Swift.
  auto queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
  dispatch_async_f(queue, nullptr, worker);
  dispatch_main();
}
