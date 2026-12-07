#pragma once

#include <cstddef>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <thread>

namespace nucleus::react {

// Work the runtime hands to the main actor: mounting, commands, Reanimated's
// UI jobs, frame callbacks, and the event beat. Tasks run in the order they
// were posted, when the main actor drains the queue; posting to an empty
// queue calls the wake, which asks the main actor to drain it.
class MainQueue final {
 public:
  using Task = std::function<void()>;
  using Wake = std::function<void()>;

  // The queue of the thread that creates it, which is the main actor's.
  MainQueue() noexcept : mainThread_(std::this_thread::get_id()) {}
  MainQueue(const MainQueue &) = delete;
  MainQueue &operator=(const MainQueue &) = delete;

  // Thread-safe. A task posted after `shutdown` is dropped.
  void post(Task task);

  // On the main actor: runs every queued task, including those the tasks
  // post, until none remain. A drain within a drain runs nothing, so a task
  // never runs inside another. Returns the number of tasks run.
  std::size_t drain();

  // Thread-safe. Replacing the wake retires the previous one outside the
  // queue's lock; a queue holding tasks wakes the new one at once.
  void setWake(Wake wake);

  // Drops the queued tasks and the wake, and accepts no more.
  void shutdown();

  bool isOnMainThread() const noexcept {
    return std::this_thread::get_id() == mainThread_;
  }

 private:
  const std::thread::id mainThread_;
  std::mutex mutex_;
  std::deque<Task> tasks_;
  std::shared_ptr<const Wake> wake_;
  bool shutDown_{false};
  bool draining_{false};
};

} // namespace nucleus::react
