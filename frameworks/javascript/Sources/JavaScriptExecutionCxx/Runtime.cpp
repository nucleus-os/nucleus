#include <JavaScriptExecutionCxx/Runtime.hpp>

#include <NitroModules/Dispatcher.hpp>
#include <NitroModules/GlobalErrorHandler.hpp>
#include <NitroModules/InstallNitro.hpp>
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <exception>
#include <future>
#include <hermes/hermes.h>
#include <map>
#include <mutex>
#include <set>
#include <stdexcept>
#include <thread>
#include <tuple>
#include <unordered_map>

namespace bitmeadow::javascript {

using namespace facebook;
using margelo::nitro::ErrorSource;

namespace {

  // A use the runtime's contract forbids. No caller can recover from one.
  [[noreturn]] void fail(const char* message) noexcept {
    std::fprintf(stderr, "JavaScriptExecution: %s\n", message);
    std::abort();
  }

  void report(ErrorSource source) noexcept {
    margelo::nitro::GlobalErrorHandler::reportError(source, std::current_exception());
  }

  void signal(const Task& task) noexcept {
    if (task)
      task();
  }

  // The environment NitroUI's runtime gives its applications.
  std::unique_ptr<facebook::hermes::HermesRuntime> makeRuntime() {
    return facebook::hermes::makeHermesRuntime(::hermes::vm::RuntimeConfig::Builder()
                                                   .withES6BlockScoping(true)
                                                   .withES6Proxy(true)
                                                   .withEnableGenerator(true)
                                                   .withEnableAsyncGenerators(true)
                                                   .withIntl(true)
                                                   .withMicrotaskQueue(true)
                                                   .build());
  }

} // namespace

// The state the handles share. The queue and its admission are behind the
// mutex. Everything else belongs to the owner's thread.
class Loop final {
public:
  explicit Loop(Driver driver) : driver(std::move(driver)) {}

  ~Loop() {
    if (runtime != nullptr)
      fail("a runtime was released before its owner closed it");
  }

  void start(const std::shared_ptr<Loop>& self, ClassRegistry classes);
  void close() noexcept;

  bool post(Task task) noexcept {
    {
      std::lock_guard lock(mutex);
      if (closed)
        return false;
      tasks.push_back(std::move(task));
    }
    signal(driver.taskQueued);
    return true;
  }

  bool hasTasks() noexcept {
    std::lock_guard lock(mutex);
    return !tasks.empty();
  }

  bool runTask() noexcept {
    check();
    Task task;
    {
      std::lock_guard lock(mutex);
      if (tasks.empty())
        return false;
      // JavaScript runs to completion: a task that arrives while a script
      // waits on native code, as in a nested loop, runs once it returned.
      if (depth != 0) {
        ++missedTasks;
        return false;
      }
      task = std::move(tasks.front());
      tasks.pop_front();
    }
    ++depth;
    try {
      task();
    } catch (...) {
      report(ErrorSource::JSCallback);
    }
    leave();
    return true;
  }

  UInt64 setTimer(UInt64 delay, bool repeats, Task callback) noexcept {
    check();
    if (runtime == nullptr)
      return 0;
    const UInt64 timer = nextTimer++;
    timers.emplace(timer, Timer{0, 0, delay, repeats, false, std::move(callback)});
    arm(timer, driver.now() + delay);
    return timer;
  }

  void clearTimer(UInt64 name) noexcept {
    check();
    auto found = timers.find(name);
    if (found == timers.end())
      return;
    const Timer& timer = found->second;
    const bool earliest = timer.waiting && *waiting.begin() == Key{timer.deadline, timer.sequence, name};
    if (timer.waiting)
      waiting.erase({timer.deadline, timer.sequence, name});
    // The callback's captures can call back in as they go.
    Task dropped = std::move(found->second.callback);
    timers.erase(found);
    if (earliest)
      signal(driver.timersChanged);
  }

  void fireTimers() noexcept {
    check();
    const UInt64 now = driver.now();
    bool fired = false;
    while (!waiting.empty() && std::get<0>(*waiting.begin()) <= now) {
      const UInt64 name = std::get<2>(*waiting.begin());
      waiting.erase(waiting.begin());
      timers.at(name).waiting = false;
      post([this, name] { runTimer(name); });
      fired = true;
    }
    if (fired)
      signal(driver.timersChanged);
  }

  Deadline nextTimerDeadline() noexcept {
    check();
    if (waiting.empty())
      return {false, 0};
    return {true, std::get<0>(*waiting.begin())};
  }

  UInt64 requestFrame(FrameCallback callback) noexcept {
    check();
    if (runtime == nullptr)
      return 0;
    const UInt64 request = nextFrame++;
    const bool first = frames.empty();
    frames.emplace(request, std::move(callback));
    if (first)
      signal(driver.frameRequested);
    return request;
  }

  void cancelFrame(UInt64 request) noexcept {
    check();
    frames.erase(request);
    delivering.erase(request);
  }

  void runFrame(UInt64 time) noexcept {
    check();
    if (frames.empty())
      return;
    if (depth != 0) {
      missedFrame = true;
      return;
    }
    delivering = std::exchange(frames, {});
    while (!delivering.empty()) {
      auto node = delivering.extract(delivering.begin());
      ++depth;
      try {
        node.mapped()(time);
      } catch (...) {
        report(ErrorSource::AnimationFrame);
      }
      leave();
    }
  }

  Evaluation evaluate(const std::string& source, const std::string& sourceURL) noexcept {
    check();
    if (runtime == nullptr)
      return {true, "The JavaScript runtime is closed", ""};
    ++depth;
    Evaluation evaluation{};
    try {
      auto value = runtime->evaluateJavaScript(std::make_shared<jsi::StringBuffer>(source), sourceURL);
      evaluation.value = value.toString(*runtime).utf8(*runtime);
    } catch (const jsi::JSError& error) {
      evaluation = {true, error.getMessage(), error.getStack()};
    } catch (const std::exception& error) {
      evaluation = {true, error.what(), ""};
    } catch (...) {
      evaluation = {true, "A script threw a native exception that carries no message", ""};
    }
    leave();
    return evaluation;
  }

  jsi::Runtime& jsi() {
    check();
    if (runtime == nullptr)
      throw std::runtime_error("The JavaScript runtime is closed");
    return *runtime;
  }

  void enter() {
    check();
    if (runtime == nullptr)
      throw std::runtime_error("The JavaScript runtime is closed");
    ++depth;
  }

  // The outermost entry ends with a microtask checkpoint, and then lets the
  // driver repeat what it asked for while JavaScript ran.
  void leave() noexcept {
    if (depth == 1)
      drainMicrotasks();
    if (--depth != 0)
      return;
    for (auto missed = std::exchange(missedTasks, 0); missed != 0; --missed)
      signal(driver.taskQueued);
    if (std::exchange(missedFrame, false))
      signal(driver.frameRequested);
  }

  bool owned() const noexcept { return std::this_thread::get_id() == owner; }

private:
  // Deadline, then the order in which timers were armed, then the name.
  using Key = std::tuple<UInt64, UInt64, UInt64>;

  struct Timer {
    UInt64 deadline;
    UInt64 sequence;
    UInt64 interval;
    bool repeats;
    bool waiting;
    Task callback;
  };

  void check() const noexcept {
    if (!owned())
      fail("a runtime was used off the thread that owns it");
  }

  void arm(UInt64 name, UInt64 deadline) noexcept {
    Timer& timer = timers.at(name);
    timer.deadline = deadline;
    timer.sequence = nextSequence++;
    timer.waiting = true;
    const auto inserted = waiting.emplace(deadline, timer.sequence, name).first;
    if (inserted == waiting.begin())
      signal(driver.timersChanged);
  }

  // A timer's task. The timer may have been cleared since it came due, and
  // its callback may clear it or any other.
  void runTimer(UInt64 name) noexcept {
    auto found = timers.find(name);
    if (found == timers.end())
      return;
    Task callback;
    if (found->second.repeats) {
      callback = found->second.callback;
    } else {
      callback = std::move(found->second.callback);
      timers.erase(found);
    }
    try {
      callback();
    } catch (...) {
      report(ErrorSource::Timer);
    }
    found = timers.find(name);
    if (found == timers.end())
      return;
    // A repeating timer keeps its period, and never falls due in the past.
    arm(name, std::max(found->second.deadline + found->second.interval, driver.now()));
  }

  // A job that throws stops Hermes's drain. Report it and run the rest.
  void drainMicrotasks() noexcept {
    for (;;) {
      try {
        if (runtime->drainMicrotasks())
          return;
      } catch (...) {
        report(ErrorSource::Microtask);
      }
    }
  }

  const std::thread::id owner = std::this_thread::get_id();
  const Driver driver;

  std::mutex mutex;
  std::deque<Task> tasks;
  bool closed = false;

  std::unique_ptr<facebook::hermes::HermesRuntime> runtime;
  // How many entries into JavaScript are on the owner's stack.
  int depth = 0;
  // What the driver tried to run while JavaScript was running.
  UInt64 missedTasks = 0;
  bool missedFrame = false;
  std::unordered_map<UInt64, Timer> timers;
  std::set<Key> waiting;
  UInt64 nextTimer = 1;
  UInt64 nextSequence = 0;
  std::map<UInt64, FrameCallback> frames;
  std::map<UInt64, FrameCallback> delivering;
  UInt64 nextFrame = 1;
};

namespace {

  // Nitro's way into the loop. Native code keeps it past the runtime, so it
  // holds the loop weakly and fails once the loop is gone or closed.
  class LoopDispatcher final : public margelo::nitro::Dispatcher {
  public:
    explicit LoopDispatcher(std::weak_ptr<Loop> loop) : loop(std::move(loop)) {}

    bool isOnDispatcher() override { return std::this_thread::get_id() == owner; }

    void runAsync(std::function<void()>&& function) override {
      if (auto loop = this->loop.lock())
        loop->post(std::move(function));
    }

    void runSync(std::function<void()>&& function) override {
      auto loop = open();
      if (isOnDispatcher()) {
        loop->enter();
        struct Entry {
          Loop& loop;
          ~Entry() { loop.leave(); }
        } entry{*loop};
        function();
        return;
      }
      // The queue owns the work, so closing the runtime fails the wait.
      auto work = std::make_shared<std::packaged_task<void()>>(std::move(function));
      auto done = work->get_future();
      if (!loop->post([work] { (*work)(); }))
        throw std::runtime_error("The JavaScript runtime is closed");
      try {
        done.get();
      } catch (const std::future_error&) {
        throw std::runtime_error("The JavaScript runtime closed before it ran the work");
      }
    }

    void enterJS(jsi::Runtime&) override { open()->enter(); }

    void leaveJS(jsi::Runtime&) noexcept override {
      if (auto loop = this->loop.lock())
        loop->leave();
    }

  private:
    std::shared_ptr<Loop> open() {
      if (auto loop = this->loop.lock())
        return loop;
      throw std::runtime_error("The JavaScript runtime is closed");
    }

    const std::thread::id owner = std::this_thread::get_id();
    const std::weak_ptr<Loop> loop;
  };

} // namespace

void Loop::start(const std::shared_ptr<Loop>& self, ClassRegistry classes) {
  runtime = makeRuntime();
  ++depth;
  margelo::nitro::install(*runtime, std::make_shared<LoopDispatcher>(self), std::move(classes));
  leave();
}

void Loop::close() noexcept {
  check();
  if (runtime == nullptr)
    return;
  if (depth != 0)
    fail("a runtime was closed while it ran JavaScript");
  std::deque<Task> dropped;
  {
    std::lock_guard lock(mutex);
    closed = true;
    dropped.swap(tasks);
  }
  // What waited holds values of the runtime, so it goes first, outside the
  // lock and on this thread.
  dropped.clear();
  waiting.clear();
  std::exchange(timers, {}).clear();
  std::exchange(frames, {}).clear();
  std::exchange(delivering, {}).clear();
  runtime.reset();
}

void append(ClassTable& classes, const ClassTable& module) noexcept {
  classes.insert(classes.end(), module.begin(), module.end());
}

ClassRegistry makeClassRegistry(const ClassTable& classes) noexcept {
  try {
    auto registry = std::make_shared<margelo::nitro::HybridClassRegistry>();
    registry->registerHybridClasses(classes);
    return registry;
  } catch (const std::exception& error) {
    fail(error.what());
  }
}

Runtime::Runtime(ClassRegistry classes, Driver driver) noexcept : loop(std::make_shared<Loop>(std::move(driver))) {
  try {
    loop->start(loop, std::move(classes));
  } catch (const std::exception& error) {
    fail(error.what());
  } catch (...) {
    fail("a runtime could not start");
  }
}

void Runtime::close() const noexcept {
  loop->close();
}

bool Runtime::post(Task task) const noexcept {
  return loop->post(std::move(task));
}

bool Runtime::hasTasks() const noexcept {
  return loop->hasTasks();
}

bool Runtime::runTask() const noexcept {
  return loop->runTask();
}

UInt64 Runtime::setTimer(UInt64 delay, bool repeats, Task callback) const noexcept {
  return loop->setTimer(delay, repeats, std::move(callback));
}

void Runtime::clearTimer(UInt64 timer) const noexcept {
  loop->clearTimer(timer);
}

void Runtime::fireTimers() const noexcept {
  loop->fireTimers();
}

Deadline Runtime::nextTimer() const noexcept {
  return loop->nextTimerDeadline();
}

UInt64 Runtime::requestFrame(FrameCallback callback) const noexcept {
  return loop->requestFrame(std::move(callback));
}

void Runtime::cancelFrame(UInt64 request) const noexcept {
  loop->cancelFrame(request);
}

void Runtime::runFrame(UInt64 time) const noexcept {
  loop->runFrame(time);
}

Evaluation Runtime::evaluate(const std::string& source, const std::string& sourceURL) const noexcept {
  return loop->evaluate(source, sourceURL);
}

jsi::Runtime& Runtime::jsi() const {
  return loop->jsi();
}

void Runtime::enterJS() const {
  loop->enter();
}

void Runtime::leaveJS() const noexcept {
  loop->leave();
}

} // namespace bitmeadow::javascript
