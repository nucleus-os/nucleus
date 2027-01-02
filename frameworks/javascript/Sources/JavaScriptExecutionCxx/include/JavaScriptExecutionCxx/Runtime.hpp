#pragma once

#include <NitroModules/HybridClassRegistry.hpp>
#include <functional>
#include <jsi/jsi.h>
#include <memory>
#include <string>
#include <swift/bridging>
#include <utility>
#include <vector>

namespace bitmeadow::javascript {

/// Nanoseconds, and the names of timers and frame requests. Swift reads
/// `uint64_t` as `UInt` on Linux and as `UInt64` on macOS. It reads this as
/// `UInt64` on both.
using UInt64 = unsigned long long;

/// Work the runtime's owner runs once.
using Task = std::function<void()>;

/// An animation frame callback. It takes the time of the frame it runs in,
/// as the host gave it.
using FrameCallback = std::function<void(UInt64)>;

/// Reads a clock in nanoseconds. It never goes back.
using Clock = std::function<UInt64()>;

/// Classes by the names scripts create them with: the table a Nitro module's
/// generated `getHybridClasses()` returns, or several of them.
using ClassTable = std::vector<margelo::nitro::HybridClassRegistry::Entry>;

/// The classes a runtime's scripts create by name, and those whose objects
/// it accepts from another runtime.
using ClassRegistry = std::shared_ptr<const margelo::nitro::HybridClassRegistry>;

/// Adds a module's classes to `classes`.
void append(ClassTable& classes, const ClassTable& module) noexcept;

/// A registry of `classes` beside Nitro's own. The process ends if two of
/// them share a name.
ClassRegistry makeClassRegistry(const ClassTable& classes) noexcept;

/// What a runtime asks of the thread that drives it.
struct SWIFT_ESCAPABLE Driver {
  /// The clock timers run against.
  Clock now;
  /// A task joined the queue. Called from any thread, once for each task.
  Task taskQueued;
  /// The earliest timer changed. Called on the owner's thread.
  Task timersChanged;
  /// The first animation frame callback of a frame is waiting. Called on the
  /// owner's thread.
  Task frameRequested;
};

/// What a script left: its completion value as a string, or the error it
/// threw with that error's stack.
struct Evaluation {
  bool threw;
  std::string value;
  std::string stack;
};

/// When a runtime's earliest timer is due, if it has one.
struct Deadline {
  bool armed;
  UInt64 time;
};

class Loop;

/// One Hermes runtime with Nitro installed, and its event loop.
///
/// The thread that creates a runtime owns it and drives its loop: it runs
/// one queued task at a time, queues the timers that came due, and runs a
/// frame's animation frame callbacks when its host presents one. The
/// microtasks a task, a callback or a script left run before the next.
/// Every member runs on the owner's thread unless it says otherwise, and the
/// process ends when one is called from another.
///
/// A value of this type is a handle, and copies name the same runtime. The
/// owner closes it before the last handle goes.
class SWIFT_ESCAPABLE Runtime final {
public:
  Runtime(ClassRegistry classes, Driver driver) noexcept;

  /// Ends the runtime: it takes no more tasks, drops the tasks, timers and
  /// frame callbacks still waiting, and destroys the Hermes runtime. Work
  /// another thread dispatches afterwards is dropped, and a thread waiting
  /// for synchronous work fails. Closing twice does nothing.
  void close() const noexcept;

  /// Queues a task from any thread. Returns false, and drops the task, once
  /// the runtime is closed.
  bool post(Task task) const noexcept;

  /// Whether a task is queued. Callable from any thread.
  bool hasTasks() const noexcept;

  /// Runs the oldest queued task and then the microtasks it left. Returns
  /// false when none is queued.
  bool runTask() const noexcept;

  /// Runs `callback` as a task once `delay` nanoseconds have passed, and
  /// then every `delay` nanoseconds if it repeats. Timers due at the same
  /// time run in the order they were set. Returns the timer's name.
  UInt64 setTimer(UInt64 delay, bool repeats, Task callback) const noexcept;

  /// Cancels a timer, including one whose task is queued. An unknown name
  /// does nothing.
  void clearTimer(UInt64 timer) const noexcept;

  /// Queues a task for each timer that is due.
  void fireTimers() const noexcept;

  /// When the earliest waiting timer is due.
  Deadline nextTimer() const noexcept;

  /// Runs `callback` in the next frame the host delivers. Returns the
  /// request's name.
  UInt64 requestFrame(FrameCallback callback) const noexcept;

  /// Cancels a frame request, including one of the frame being delivered. An
  /// unknown name does nothing.
  void cancelFrame(UInt64 request) const noexcept;

  /// Runs the callbacks requested before this frame, in the order they were
  /// requested, each followed by the microtasks it left. A callback
  /// requested during the frame waits for the next.
  void runFrame(UInt64 time) const noexcept;

  /// Runs a script and then the microtasks it left.
  Evaluation evaluate(const std::string& source, const std::string& sourceURL) const noexcept;

  /// The JavaScript runtime, for native code that installs into it or calls
  /// it directly. Throws once the runtime is closed.
  facebook::jsi::Runtime& jsi() const;

  /// Calls `function` as one entry into JavaScript: the microtasks it left
  /// run when the outermost entry returns.
  template <typename Function>
  decltype(auto) enter(Function&& function) const {
    struct Entry {
      const Runtime& runtime;
      explicit Entry(const Runtime& runtime) : runtime(runtime) { runtime.enterJS(); }
      ~Entry() { runtime.leaveJS(); }
    } entry{*this};
    return std::invoke(std::forward<Function>(function));
  }

private:
  void enterJS() const;
  void leaveJS() const noexcept;

  std::shared_ptr<Loop> loop;
};

} // namespace bitmeadow::javascript
