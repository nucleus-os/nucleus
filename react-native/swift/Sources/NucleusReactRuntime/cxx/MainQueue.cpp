#include "MainQueue.hpp"

#include <utility>

namespace nucleus::react {

void MainQueue::post(Task task) {
  std::shared_ptr<const Wake> wake;
  {
    std::lock_guard lock(mutex_);
    if (shutDown_) {
      return;
    }
    const bool wasEmpty = tasks_.empty();
    tasks_.push_back(std::move(task));
    if (wasEmpty) {
      wake = wake_;
    }
  }
  if (wake != nullptr && *wake) {
    (*wake)();
  }
}

std::size_t MainQueue::drain() {
  {
    std::lock_guard lock(mutex_);
    if (draining_) {
      return 0;
    }
    draining_ = true;
  }
  std::size_t ran = 0;
  while (true) {
    Task task;
    {
      std::lock_guard lock(mutex_);
      if (tasks_.empty()) {
        draining_ = false;
        return ran;
      }
      task = std::move(tasks_.front());
      tasks_.pop_front();
    }
    task();
    ++ran;
  }
}

void MainQueue::setWake(Wake wake) {
  std::shared_ptr<const Wake> next;
  if (wake) {
    next = std::make_shared<const Wake>(std::move(wake));
  }
  std::shared_ptr<const Wake> retired;
  bool pending = false;
  {
    std::lock_guard lock(mutex_);
    if (shutDown_) {
      return;
    }
    retired = std::exchange(wake_, next);
    pending = !tasks_.empty();
  }
  // The previous wake's captures are released outside the lock.
  retired.reset();
  if (pending && next != nullptr && *next) {
    (*next)();
  }
}

void MainQueue::shutdown() {
  std::deque<Task> dropped;
  std::shared_ptr<const Wake> retired;
  {
    std::lock_guard lock(mutex_);
    shutDown_ = true;
    dropped.swap(tasks_);
    retired = std::exchange(wake_, nullptr);
  }
}

} // namespace nucleus::react
