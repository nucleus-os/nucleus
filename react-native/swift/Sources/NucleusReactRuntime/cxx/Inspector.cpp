#include "InspectorHostImpl.hpp"

#include <jsinspector-modern/HostCommand.h>
#include <jsinspector-modern/InspectorInterfaces.h>
#include <jsinspector-modern/InspectorPackagerConnection.h>

#include <oscompat/OSCompat.h>

#include <algorithm>
#include <cerrno>
#include <chrono>
#include <ctime>
#include <map>
#include <mutex>
#include <optional>
#include <utility>

namespace nucleus::react {

namespace inspector = facebook::react::jsinspector_modern;
using facebook::react::TaskDispatchThread;

InspectorHostDelegate::InspectorHostDelegate(
    Reload reload,
    PausedMessage pausedMessage,
    Tracing tracing) noexcept
    : reload_(std::move(reload)),
      pausedMessage_(std::move(pausedMessage)),
      tracing_(std::move(tracing)) {}

void InspectorHostDelegate::reload() const noexcept {
  if (reload_) reload_();
}

void InspectorHostDelegate::setPausedMessage(bool paused, const std::string &message)
    const noexcept {
  if (pausedMessage_) pausedMessage_(paused, message);
}

void InspectorHostDelegate::setTracing(bool tracing) const noexcept {
  if (tracing_) tracing_(tracing);
}

namespace {

// Runs `task` on `thread`, at once when already on it, as React Native's
// inspector thread does, so the protocol's own calls back into the page stay
// in order.
void invokeElsePost(
    const std::weak_ptr<TaskDispatchThread> &thread,
    std::function<void()> task,
    std::chrono::milliseconds delay = std::chrono::milliseconds::zero()) {
  auto strong = thread.lock();
  if (!strong) return;
  if (delay == std::chrono::milliseconds::zero() && strong->isOnThread()) {
    task();
  } else {
    strong->runAsync(std::move(task), delay);
  }
}

// Metro's device socket, over the runtime's network transport. Transport
// callbacks arrive on its threads and are delivered on the inspector's.
class TransportWebSocket final : public inspector::IWebSocket {
 public:
  TransportWebSocket(
      const NetworkTransport &transport,
      const std::string &url,
      std::weak_ptr<inspector::IWebSocketDelegate> delegate,
      std::weak_ptr<TaskDispatchThread> thread)
      : socket_(transport.createWebSocket(NetworkWebSocketCallbacks{
            [delegate, thread](bool connected, const std::string &error) {
              invokeElsePost(thread, [delegate, connected, error] {
                if (auto strong = delegate.lock()) {
                  if (connected) {
                    strong->didOpen();
                  } else {
                    // Metro not running is the usual cause, which React
                    // Native's hosts report without an error log.
                    strong->didFailWithError(ECONNREFUSED, error);
                  }
                }
              });
            },
            [delegate, thread](const std::string &message) {
              invokeElsePost(thread, [delegate, message] {
                if (auto strong = delegate.lock()) strong->didReceiveMessage(message);
              });
            },
            [](const NetworkBytes &) {},
            [delegate, thread](const std::string &) {
              invokeElsePost(thread, [delegate] {
                if (auto strong = delegate.lock()) strong->didClose();
              });
            }})) {
    socket_.connect(url);
  }

  ~TransportWebSocket() override {
    socket_.close("inspector connection closed");
  }

  void send(std::string_view message) override {
    socket_.send(std::string(message));
  }

 private:
  NetworkWebSocket socket_;
};

class PackagerConnectionDelegate final : public inspector::InspectorPackagerConnectionDelegate {
 public:
  PackagerConnectionDelegate(NetworkTransport transport, std::weak_ptr<TaskDispatchThread> thread)
      : transport_(std::move(transport)), thread_(std::move(thread)) {}

  std::unique_ptr<inspector::IWebSocket> connectWebSocket(
      const std::string &url,
      std::weak_ptr<inspector::IWebSocketDelegate> delegate) override {
    return std::make_unique<TransportWebSocket>(transport_, url, std::move(delegate), thread_);
  }

  void scheduleCallback(std::function<void(void)> callback, std::chrono::milliseconds delay)
      override {
    invokeElsePost(thread_, std::move(callback), delay);
  }

 private:
  NetworkTransport transport_;
  std::weak_ptr<TaskDispatchThread> thread_;
};

// `nanoseconds` on the host's monotonic presentation clock, CLOCK_MONOTONIC, as
// a time on the steady clock the inspector's trace is timed with.
facebook::react::HighResTimeStamp fromPresentationClock(std::uint64_t nanoseconds) {
  timespec now{};
  clock_gettime(CLOCK_MONOTONIC, &now);
  const auto steadyNow = std::chrono::steady_clock::now();
  const auto monotonicNow = static_cast<std::int64_t>(now.tv_sec) * 1'000'000'000 + now.tv_nsec;
  return facebook::react::HighResTimeStamp::fromChronoSteadyClockTimePoint(
      steadyNow +
      std::chrono::nanoseconds(static_cast<std::int64_t>(nanoseconds) - monotonicNow));
}

} // namespace

// The page: React Native's host target and what DevTools asks of the host.
// Everything here runs on the inspector's thread.
class InspectorPage final : public inspector::HostTargetDelegate,
                            public inspector::HostTargetTracingDelegate,
                            public std::enable_shared_from_this<InspectorPage> {
 public:
  InspectorPage(
      NetworkTransport transport,
      std::string appIdentifier,
      std::string deviceName,
      InspectorHostDelegate delegate,
      std::weak_ptr<TaskDispatchThread> thread)
      : transport_(std::move(transport)),
        appIdentifier_(std::move(appIdentifier)),
        deviceName_(std::move(deviceName)),
        delegate_(std::move(delegate)),
        thread_(std::move(thread)) {}

  void open() {
    target_ = inspector::HostTarget::create(
        *this, [thread = thread_](std::function<void()> &&callback) {
          invokeElsePost(thread, std::move(callback));
        });
    pageID_ = inspector::getInspectorInstance().addPage(
        appIdentifier_,
        "Hermes",
        [target = std::weak_ptr(target_)](std::unique_ptr<inspector::IRemoteConnection> remote)
            -> std::unique_ptr<inspector::ILocalConnection> {
          if (auto strong = target.lock()) return strong->connect(std::move(remote));
          // The page is closing.
          return nullptr;
        },
        {.nativePageReloads = true, .nativeSourceCodeFetching = true});
  }

  void close() {
    connection_.reset();
    if (pageID_) {
      inspector::getInspectorInstance().removePage(*pageID_);
      pageID_.reset();
    }
    target_.reset();
  }

  inspector::HostTarget &target() { return *target_; }

  void connect(const std::string &url) {
    if (!connection_ || connectionURL_ != url) {
      connectionURL_ = url;
      connection_ = std::make_unique<inspector::InspectorPackagerConnection>(
          url, deviceName_, appIdentifier_,
          std::make_unique<PackagerConnectionDelegate>(transport_, thread_));
    }
    if (!connection_->isConnected()) connection_->connect();
  }

  void resume() {
    if (target_) target_->sendCommand(inspector::HostCommand::DebuggerResume);
  }

  // Tracing starts and stops on this thread, so a frame recorded here sees
  // whether a trace is recording and never reaches a stopped one.
  void recordFrame(
      std::uint64_t thread,
      facebook::react::HighResTimeStamp begin,
      facebook::react::HighResTimeStamp end,
      facebook::react::HighResDuration vsyncInterval) {
    if (!tracing_ || !target_) return;
    target_->recordFrameTimings(
        {nextFrame_++, thread, begin, std::max(begin, end), std::nullopt, vsyncInterval});
  }

  inspector::HostTargetTracingDelegate *getTracingDelegate() override { return this; }

  // Called while the host target holds its tracing lock, which recording a
  // frame takes, so the first frame is recorded in a task of its own.
  void onTracingStarted(inspector::tracing::Mode, bool) override {
    tracing_ = true;
    nextFrame_ = 0;
    // A first frame marks where the trace starts, as React Native's hosts
    // record one.
    const auto now = facebook::react::HighResTimeStamp::now();
    if (auto thread = thread_.lock()) {
      thread->runAsync([page = weak_from_this(),
                        id = facebook::react::oscompat::getCurrentThreadId(),
                        now] {
        if (auto strong = page.lock()) {
          strong->recordFrame(id, now, now, facebook::react::HighResDuration::zero());
        }
      });
    }
    delegate_.setTracing(true);
  }

  void onTracingStopped() override {
    tracing_ = false;
    delegate_.setTracing(false);
  }

  inspector::HostTargetMetadata getMetadata() override {
    return {
        .appDisplayName = appIdentifier_,
        .appIdentifier = appIdentifier_,
        .deviceName = deviceName_,
        .integrationName = "Nucleus",
#if defined(__linux__)
        .platform = "linux",
#elif defined(__APPLE__)
        .platform = "macos",
#endif
    };
  }

  void onReload(const PageReloadRequest &) override { delegate_.reload(); }

  void onSetPausedInDebuggerMessage(const OverlaySetPausedInDebuggerMessageRequest &request)
      override {
    delegate_.setPausedMessage(request.message.has_value(), request.message.value_or(""));
  }

  // DevTools fetches source maps and sources through the page, so it reads
  // them over the same transport the runtime loads its bundle with.
  void loadNetworkResource(
      const inspector::LoadNetworkResourceRequest &params,
      inspector::ScopedExecutor<inspector::NetworkRequestListener> executor) override {
    struct Response {
      std::mutex mutex;
      std::uint16_t status{0};
      inspector::Headers headers;
    };
    auto response = std::make_shared<Response>();
    NetworkHTTPRequest request;
    request.method = "GET";
    request.url = params.url;
    transport_.startHTTPRequest(
        request,
        NetworkHTTPCallbacks{
            [](std::int64_t, std::int64_t) {},
            [response](std::uint16_t status) {
              std::lock_guard lock(response->mutex);
              response->status = status;
              response->headers.clear();
            },
            [response](const std::string &name, const std::string &value) {
              std::lock_guard lock(response->mutex);
              response->headers.insert_or_assign(name, value);
            },
            [response, executor] {
              std::uint16_t status = 0;
              inspector::Headers headers;
              {
                std::lock_guard lock(response->mutex);
                status = response->status;
                headers = response->headers;
              }
              executor([status, headers = std::move(headers)](
                           inspector::NetworkRequestListener &listener) {
                listener.onHeaders(status, headers);
              });
            },
            [executor](std::int64_t, std::int64_t, const NetworkBytes &bytes) -> std::int64_t {
              executor([data = std::string(bytes.begin(), bytes.end())](
                           inspector::NetworkRequestListener &listener) {
                listener.onData(data);
              });
              return static_cast<std::int64_t>(bytes.size());
            },
            [executor, url = params.url](const std::string &error, bool timedOut) {
              if (error.empty() && !timedOut) {
                executor([](inspector::NetworkRequestListener &listener) {
                  listener.onCompletion();
                });
              } else {
                executor([message = "Failed to load " + url + ": " +
                              (timedOut ? std::string("timed out") : error)](
                             inspector::NetworkRequestListener &listener) {
                  listener.onError(message);
                });
              }
            }});
  }

 private:
  NetworkTransport transport_;
  std::string appIdentifier_;
  std::string deviceName_;
  InspectorHostDelegate delegate_;
  std::weak_ptr<TaskDispatchThread> thread_;
  std::shared_ptr<inspector::HostTarget> target_;
  std::optional<int> pageID_;
  std::unique_ptr<inspector::InspectorPackagerConnection> connection_;
  std::string connectionURL_;
  bool tracing_{false};
  inspector::tracing::FrameSequenceId nextFrame_{0};
};

InspectorHostImpl::InspectorHostImpl(
    NetworkTransport transport,
    std::string appIdentifier,
    std::string deviceName,
    InspectorHostDelegate delegate)
    : thread_(std::make_shared<TaskDispatchThread>("NucleusInspector")),
      page_(std::make_shared<InspectorPage>(
          std::move(transport),
          std::move(appIdentifier),
          std::move(deviceName),
          std::move(delegate),
          thread_)) {
  thread_->runSync([page = page_] { page->open(); });
}

InspectorHostImpl::~InspectorHostImpl() {
  thread_->runSync([page = page_] { page->close(); });
  thread_->quit();
}

void InspectorHostImpl::connect(std::string url) {
  invokeElsePost(thread_, [page = std::weak_ptr(page_), url = std::move(url)] {
    if (auto strong = page.lock()) strong->connect(url);
  });
}

void InspectorHostImpl::resume() {
  invokeElsePost(thread_, [page = std::weak_ptr(page_)] {
    if (auto strong = page.lock()) strong->resume();
  });
}

void InspectorHostImpl::recordFrame(
    std::uint64_t predictedPresentationNanoseconds,
    std::uint64_t vsyncIntervalNanoseconds) {
  const auto thread = facebook::react::oscompat::getCurrentThreadId();
  const auto begin = facebook::react::HighResTimeStamp::now();
  const auto end = fromPresentationClock(predictedPresentationNanoseconds);
  const auto vsync = facebook::react::HighResDuration::fromNanoseconds(
      static_cast<std::int64_t>(vsyncIntervalNanoseconds));
  invokeElsePost(thread_, [page = std::weak_ptr(page_), thread, begin, end, vsync] {
    if (auto strong = page.lock()) strong->recordFrame(thread, begin, end, vsync);
  });
}

std::unique_ptr<InspectorRuntimeRegistration> InspectorHostImpl::registerRuntime(
    inspector::RuntimeTargetDelegate &delegate,
    facebook::react::RuntimeExecutor executor) {
  std::unique_ptr<InspectorRuntimeRegistration> registration(new InspectorRuntimeRegistration());
  registration->host_ = shared_from_this();
  thread_->runSync([&] {
    auto &instance = page_->target().registerInstance(registration->instanceDelegate_);
    registration->instance_ = &instance;
    registration->runtime_ = &instance.registerRuntime(delegate, std::move(executor));
  });
  return registration;
}

InspectorRuntimeRegistration::~InspectorRuntimeRegistration() {
  if (!host_ || instance_ == nullptr) return;
  host_->thread_->runSync([this] {
    instance_->unregisterRuntime(*runtime_);
    host_->page_->target().unregisterInstance(*instance_);
  });
}

bool InspectorHost::isAvailable() noexcept {
#ifdef REACT_NATIVE_DEBUGGER_ENABLED
  return true;
#else
  return false;
#endif
}

InspectorHost::InspectorHost(
    NetworkTransport transport,
    std::string appIdentifier,
    std::string deviceName,
    InspectorHostDelegate delegate)
    : impl_(std::make_shared<InspectorHostImpl>(
          std::move(transport),
          std::move(appIdentifier),
          std::move(deviceName),
          std::move(delegate))) {}

void InspectorHost::connect(const std::string &url) const noexcept {
  if (impl_) impl_->connect(url);
}

void InspectorHost::resume() const noexcept {
  if (impl_) impl_->resume();
}

void InspectorHost::recordFrame(
    std::uint64_t predictedPresentationNanoseconds,
    std::uint64_t vsyncIntervalNanoseconds) const noexcept {
  if (impl_) impl_->recordFrame(predictedPresentationNanoseconds, vsyncIntervalNanoseconds);
}

} // namespace nucleus::react
