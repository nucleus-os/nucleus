#include "TaskThread.hpp"

#include <future>
#include <memory>
#include <utility>

#if defined(__APPLE__)
#include <pthread.h>
#elif defined(__linux__)
#include <pthread.h>
#endif

namespace nucleus::react {

TaskThread::TaskThread(std::string name) : name_(std::move(name)) {
  std::promise<void> started;
  auto running = started.get_future();
  thread_ = std::thread([this, &started] {
    {
      std::lock_guard lock(mutex_);
      threadID_ = std::this_thread::get_id();
    }
#if defined(__APPLE__)
    pthread_setname_np(name_.c_str());
#elif defined(__linux__)
    // Linux limits a thread's name to 15 bytes.
    pthread_setname_np(pthread_self(), name_.substr(0, 15).c_str());
#endif
    started.set_value();
    loop();
  });
  running.wait();
}

TaskThread::~TaskThread() {
  stop();
}

void TaskThread::post(Task task, std::chrono::milliseconds delay) {
  {
    std::lock_guard lock(mutex_);
    if (stopping_) {
      return;
    }
    if (delay <= std::chrono::milliseconds::zero()) {
      ready_.push_back(std::move(task));
    } else {
      delayed_.emplace(std::make_pair(Clock::now() + delay, nextSequence_++), std::move(task));
    }
  }
  wake_.notify_one();
}

void TaskThread::runSync(Task task) {
  if (isOnThread()) {
    task();
    return;
  }
  // The promise is kept by the posted task, which signals when it runs or,
  // dropped at `stop`, when it is destroyed.
  auto done = std::make_shared<std::promise<void>>();
  auto finished = done->get_future();
  auto signal = std::shared_ptr<void>(nullptr, [done](void *) { done->set_value(); });
  post([signal = std::move(signal), task = std::move(task)] { task(); });
  finished.wait();
}

bool TaskThread::isOnThread() const noexcept {
  std::lock_guard lock(mutex_);
  return std::this_thread::get_id() == threadID_;
}

void TaskThread::stop() {
  std::deque<Task> dropped;
  std::map<std::pair<Clock::time_point, std::uint64_t>, Task> droppedDelayed;
  {
    std::lock_guard lock(mutex_);
    if (stopping_) {
      return;
    }
    stopping_ = true;
  }
  wake_.notify_one();
  if (thread_.joinable()) {
    thread_.join();
  }
  {
    std::lock_guard lock(mutex_);
    dropped.swap(ready_);
    droppedDelayed.swap(delayed_);
  }
  // The dropped tasks are destroyed here, outside the lock, as their
  // captures may post or stop in their destructors.
}

void TaskThread::loop() {
  std::unique_lock lock(mutex_);
  while (true) {
    const auto now = Clock::now();
    while (!delayed_.empty() && delayed_.begin()->first.first <= now) {
      ready_.push_back(std::move(delayed_.begin()->second));
      delayed_.erase(delayed_.begin());
    }
    if (stopping_) {
      return;
    }
    if (ready_.empty()) {
      if (delayed_.empty()) {
        wake_.wait(lock);
      } else {
        wake_.wait_until(lock, delayed_.begin()->first.first);
      }
      continue;
    }
    auto task = std::move(ready_.front());
    ready_.pop_front();
    lock.unlock();
    task();
    // The task's captures go before the next task runs.
    task = nullptr;
    lock.lock();
  }
}

} // namespace nucleus::react
