#pragma once

#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <map>
#include <mutex>
#include <string>
#include <thread>

namespace nucleus::react {

// A thread that runs tasks one at a time, in the order they were posted: the
// React runtime's JavaScript thread, and the inspector's. A delayed task joins
// the queue when it falls due, after the tasks already in it, and delayed
// tasks due at the same time keep the order they were posted in.
//
// `stop` runs nothing more: it finishes the task in progress, drops the rest,
// and joins the thread. A thread is stopped from elsewhere, never from one of
// its own tasks.
class TaskThread final {
 public:
  using Task = std::function<void()>;

  explicit TaskThread(std::string name);
  ~TaskThread();
  TaskThread(const TaskThread &) = delete;
  TaskThread &operator=(const TaskThread &) = delete;

  // Queues `task`, to run once `delay` has passed. A task posted after `stop`
  // is dropped.
  void post(Task task, std::chrono::milliseconds delay = std::chrono::milliseconds::zero());

  // Runs `task` on the thread and returns once it has run: at once when
  // called on the thread, otherwise after every task posted before it.
  // Returns without running it when the thread stops first.
  void runSync(Task task);

  bool isOnThread() const noexcept;

  void stop();

 private:
  using Clock = std::chrono::steady_clock;

  void loop();

  std::string name_;
  mutable std::mutex mutex_;
  std::condition_variable wake_;
  std::deque<Task> ready_;
  // Keyed by due time and then by posting order.
  std::map<std::pair<Clock::time_point, std::uint64_t>, Task> delayed_;
  std::uint64_t nextSequence_{0};
  bool stopping_{false};
  std::thread::id threadID_;
  std::thread thread_;
};

} // namespace nucleus::react
