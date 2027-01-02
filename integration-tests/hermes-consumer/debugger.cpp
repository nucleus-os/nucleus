// Drives the debugger of a development Hermes tree as an inspector does: it
// creates a Chrome DevTools Protocol agent for a runtime, enables the
// Runtime and Debugger domains, evaluates an expression, and sets a
// breakpoint a script then pauses at until the inspector resumes it.
//
// The runtime stays on the main thread, which runs the tasks the agent
// hands it. A second thread is the inspector: it sends commands and reads
// the agent's messages.
//
// Usage: debugger

#include <hermes/cdp/CDPAgent.h>
#include <hermes/cdp/CDPDebugAPI.h>
#include <hermes/hermes.h>
#include <jsi/jsi.h>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <exception>
#include <functional>
#include <future>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace jsi = facebook::jsi;
namespace cdp = facebook::hermes::cdp;
using facebook::hermes::HermesRuntime;

namespace {

/// How long the inspector waits for a message the agent owes it. Nothing
/// here measures time: a missing message fails the check instead of hanging.
constexpr std::chrono::seconds patience{60};

/// The tasks that need the runtime, in the order they arrived.
class Tasks {
 public:
  void push(std::function<void(HermesRuntime &)> task) {
    {
      std::lock_guard<std::mutex> lock(mutex_);
      tasks_.push_back(std::move(task));
    }
    arrived_.notify_one();
  }

  /// Ends run once every task before this call has run.
  void finish() {
    push(nullptr);
  }

  /// Runs tasks on the calling thread until finish.
  void run(HermesRuntime &runtime) {
    for (;;) {
      std::function<void(HermesRuntime &)> task;
      {
        std::unique_lock<std::mutex> lock(mutex_);
        arrived_.wait(lock, [this] { return !tasks_.empty(); });
        task = std::move(tasks_.front());
        tasks_.pop_front();
      }
      if (!task)
        return;
      task(runtime);
    }
  }

  /// Runs the tasks that remain, without waiting for more.
  void drain(HermesRuntime &runtime) {
    for (;;) {
      std::function<void(HermesRuntime &)> task;
      {
        std::lock_guard<std::mutex> lock(mutex_);
        if (tasks_.empty())
          return;
        task = std::move(tasks_.front());
        tasks_.pop_front();
      }
      if (task)
        task(runtime);
    }
  }

 private:
  std::mutex mutex_;
  std::condition_variable arrived_;
  std::deque<std::function<void(HermesRuntime &)>> tasks_;
};

/// The agent's responses and events, as the inspector receives them.
class Messages {
 public:
  void push(const std::string &message) {
    {
      std::lock_guard<std::mutex> lock(mutex_);
      messages_.push_back(message);
    }
    arrived_.notify_all();
  }

  /// Takes the earliest message that contains \p fragment. Responses and
  /// events interleave, so the others stay for later calls. Returns an empty
  /// string when none arrives.
  std::string take(const std::string &fragment) {
    std::unique_lock<std::mutex> lock(mutex_);
    std::string found;
    arrived_.wait_for(lock, patience, [&] {
      for (auto it = messages_.begin(); it != messages_.end(); ++it) {
        if (it->find(fragment) != std::string::npos) {
          found = std::move(*it);
          messages_.erase(it);
          return true;
        }
      }
      return false;
    });
    return found;
  }

 private:
  std::mutex mutex_;
  std::condition_variable arrived_;
  std::vector<std::string> messages_;
};

std::atomic<int> failures{0};

void expect(bool passed, const std::string &what) {
  if (!passed) {
    std::fprintf(stderr, "failed: %s\n", what.c_str());
    failures++;
  }
}

bool contains(const std::string &message, const char *fragment) {
  return message.find(fragment) != std::string::npos;
}

/// The script the breakpoint stops. Its second line is line 1 to the
/// protocol, which counts from zero.
const char *script = "var reached = 'started';\n"
                     "reached = 'passed the breakpoint';\n"
                     "reached = 'finished';\n";

void inspect(
    cdp::CDPAgent &agent,
    cdp::CDPDebugAPI &debugging,
    Messages &messages,
    Tasks &tasks) {
  agent.handleCommand(R"({"id":1,"method":"Runtime.enable"})");
  expect(!messages.take(R"("id":1)").empty(), "Runtime.enable answers");
  agent.handleCommand(R"({"id":2,"method":"Debugger.enable"})");
  expect(!messages.take(R"("id":2)").empty(), "Debugger.enable answers");

  agent.handleCommand(
      R"({"id":3,"method":"Runtime.evaluate","params":{"expression":"6 * 7"}})");
  std::string evaluated = messages.take(R"("id":3)");
  expect(
      contains(evaluated, R"("value":42)"),
      "Runtime.evaluate returns 42, not " + evaluated);

  agent.handleCommand(
      R"({"id":4,"method":"Debugger.setBreakpointByUrl",)"
      R"("params":{"url":"paused.js","lineNumber":1}})");
  std::string breakpoint = messages.take(R"("id":4)");
  expect(
      contains(breakpoint, R"("breakpointId")"),
      "Debugger.setBreakpointByUrl returns a breakpoint, not " + breakpoint);

  std::atomic<bool> finished{false};
  tasks.push([&finished](HermesRuntime &runtime) {
    runtime.evaluateJavaScript(
        std::make_shared<jsi::StringBuffer>(script), "paused.js");
    finished = true;
  });

  // Hermes reports the breakpoint's place in the script once the script
  // loads, and names no breakpoint in the pause itself.
  std::string resolved =
      messages.take(R"("method":"Debugger.breakpointResolved")");
  expect(
      contains(resolved, R"("lineNumber":1)"),
      "the breakpoint resolves to line 1 of the script: " + resolved);
  std::string paused = messages.take(R"("method":"Debugger.paused")");
  expect(
      contains(paused, R"("lineNumber":1)"),
      "the script pauses at the breakpoint on line 1: " + paused);
  expect(!finished, "the script waits at the breakpoint");
  if (paused.empty()) {
    // Without the pause there is no script to resume, and a script that
    // stopped anywhere else holds the main thread for good.
    std::fprintf(stderr, "failed: the debugger never paused\n");
    std::_Exit(1);
  }

  // The debugger's own interface answers on the paused runtime's thread.
  // Its header declares an empty class when it is compiled without the
  // debugger, so this also shows that the tree's headers and its archive
  // agree.
  auto &debugger = debugging.asyncDebuggerAPI();
  std::promise<bool> asked;
  std::future<bool> answer = asked.get_future();
  debugger.triggerInterrupt_TS(
      [&](HermesRuntime &) { asked.set_value(debugger.isPaused()); });
  if (answer.wait_for(patience) != std::future_status::ready) {
    // The interrupt still refers to this function's state, so nothing may
    // run after it gives up.
    std::fprintf(stderr, "failed: the debugger's interface never answered\n");
    std::_Exit(1);
  }
  expect(answer.get(), "the debugger's interface reports the pause");

  agent.handleCommand(R"({"id":5,"method":"Debugger.resume"})");
  expect(!messages.take(R"("id":5)").empty(), "Debugger.resume answers");
  if (messages.take(R"("method":"Debugger.resumed")").empty()) {
    // The script still holds the main thread, so nothing can end this
    // program but the inspector.
    std::fprintf(stderr, "failed: the script never resumed\n");
    std::_Exit(1);
  }

  // The tasks run in order, so this one follows the script's. It reads this
  // function's state, so the inspector stays until it has run.
  std::promise<void> checking;
  std::future<void> checked = checking.get_future();
  tasks.push([&finished, &checking](HermesRuntime &runtime) {
    expect(finished, "the script finishes once resumed");
    std::string reached =
        runtime.global().getProperty(runtime, "reached").toString(runtime).utf8(
            runtime);
    expect(reached == "finished", "the script ran to its end, not " + reached);
    checking.set_value();
  });
  if (checked.wait_for(patience) != std::future_status::ready) {
    std::fprintf(stderr, "failed: the script never finished\n");
    std::_Exit(1);
  }
  tasks.finish();
}

void run() {
  std::unique_ptr<HermesRuntime> runtime = facebook::hermes::makeHermesRuntime();
  std::unique_ptr<cdp::CDPDebugAPI> debugging =
      cdp::CDPDebugAPI::create(*runtime);
  Tasks tasks;
  Messages messages;
  std::unique_ptr<cdp::CDPAgent> agent = cdp::CDPAgent::create(
      1,
      *debugging,
      [&tasks](std::function<void(HermesRuntime &)> task) {
        tasks.push(std::move(task));
      },
      [&messages](const std::string &message) { messages.push(message); });

  std::thread inspector(
      [&] { inspect(*agent, *debugging, messages, tasks); });
  tasks.run(*runtime);
  inspector.join();

  // The agent may hand over more tasks as it goes, and they run before the
  // debugging state they refer to does.
  agent.reset();
  tasks.drain(*runtime);
  debugging.reset();
}

} // namespace

int main() {
  try {
    run();
  } catch (const std::exception &error) {
    std::fprintf(stderr, "failed: %s\n", error.what());
    return 1;
  }
  return failures == 0 ? 0 : 1;
}
