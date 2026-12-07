#pragma once

namespace nucleus::react {

// Which calls may touch one React runtime's JavaScript state.
//
// A runtime has a single owner that calls it one call at a time: on Nucleus,
// the `ReactView` that hosts it, isolated to the main actor. The owner's calls
// are serialized, but nothing ties them to one OS thread: a Swift executor
// may run consecutive jobs of the same actor on different threads. So the
// runtime never asks "is this the thread that created me?". It asks "is my
// owner's call in progress on this thread?", which the facade answers by
// entering a `Scope` for the duration of each call it receives.
//
// Work arriving outside a scope — a network callback, a timer worker, a
// device event from another subsystem — is queued and drained by the owner,
// never run where it arrived.
class JavaScriptExecutionContext final {
 public:
  JavaScriptExecutionContext() = default;
  JavaScriptExecutionContext(const JavaScriptExecutionContext &) = delete;
  JavaScriptExecutionContext &operator=(const JavaScriptExecutionContext &) = delete;

  // Marks the owner's call in progress on the current thread until the scope
  // ends. Scopes nest; the innermost one is the current context, so a call
  // into a second runtime from within the first makes only the second
  // current.
  class Scope final {
   public:
    explicit Scope(const JavaScriptExecutionContext &context) noexcept
        : previous_(current_) {
      current_ = &context;
    }
    ~Scope() { current_ = previous_; }
    Scope(const Scope &) = delete;
    Scope &operator=(const Scope &) = delete;

   private:
    const JavaScriptExecutionContext *previous_;
  };

  // Whether the owner's call is in progress on the current thread.
  bool isCurrent() const noexcept { return current_ == this; }

 private:
  static inline thread_local const JavaScriptExecutionContext *current_ = nullptr;
};

} // namespace nucleus::react
