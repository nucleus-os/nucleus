#include "NucleusNetworkClients.hpp"

#include <react/http/IHttpClient.h>
#include <react/http/IWebSocketClient.h>
#include <react/networking/NetworkReporter.h>

#include <folly/io/IOBuf.h>

#include <atomic>
#include <cstdint>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <utility>
#include <vector>

namespace nucleus::react {

namespace {

using facebook::react::http::Body;
using facebook::react::http::Headers;
using facebook::react::http::NetworkCallbacks;

using facebook::react::NetworkReporter;

constexpr std::size_t maximumBufferedResponseBodyBytes = 64 * 1024 * 1024;

// Each request and socket reports to React Native DevTools' network panel
// under an identifier of its own. The reporter does nothing in a build
// without the inspector, or while no debugger has the panel enabled.
std::string nextInspectorRequestID() {
  static std::atomic<std::uint64_t> next{1};
  return "nucleus-" + std::to_string(next.fetch_add(1, std::memory_order_relaxed));
}

facebook::react::Headers inspectorHeaders(const Headers &headers) {
  facebook::react::Headers result;
  for (const auto &[name, value] : headers) {
    result.insert_or_assign(name, value);
  }
  return result;
}

struct HTTPCallbackState final {
  HTTPCallbackState(NetworkCallbacks value, std::string url)
      : callbacks(std::move(value)),
        url(std::move(url)),
        inspectorRequestID(nextInspectorRequestID()) {}

  std::mutex mutex;
  NetworkCallbacks callbacks;
  const std::string url;
  const std::string inspectorRequestID;
  // The body as received, kept for the network panel only while a debugger
  // has it enabled, and only when the response is streamed to JavaScript
  // rather than buffered below.
  std::string inspectedBody;
  std::int64_t receivedBytes{0};
  Headers responseHeaders;
  std::vector<std::uint8_t> responseBody;
  std::uint16_t responseStatus{0};
  bool bufferingFailed{false};
  bool responseDelivered{false};
  bool completed{false};
};

NetworkHTTPCallbacks makeHTTPCallbacks(
    const std::shared_ptr<HTTPCallbackState> &state) {
  return NetworkHTTPCallbacks{
      [state](std::int64_t sent, std::int64_t total) {
        if (state->callbacks.onUploadProgress) {
          state->callbacks.onUploadProgress(sent, total);
        }
      },
      [state](std::uint16_t status) {
        std::lock_guard lock(state->mutex);
        state->responseHeaders.clear();
        state->responseDelivered = false;
        state->responseStatus = status;
      },
      [state](const std::string &name, const std::string &value) {
        std::lock_guard lock(state->mutex);
        state->responseHeaders.emplace_back(name, value);
      },
      [state] {
        facebook::react::http::OnResponse callback;
        Headers headers;
        std::uint16_t status = 0;
        {
          std::lock_guard lock(state->mutex);
          if (state->completed || state->responseDelivered) return;
          state->responseDelivered = true;
          callback = state->callbacks.onResponse;
          headers = state->responseHeaders;
          status = state->responseStatus;
        }
        NetworkReporter::getInstance().reportResponseStart(
            state->inspectorRequestID,
            {.url = state->url, .statusCode = status, .headers = inspectorHeaders(headers)},
            0);
        if (callback) callback(status, std::move(headers));
      },
      [state](std::int64_t received, std::int64_t total,
              const std::vector<std::uint8_t> &bytes) -> std::int64_t {
        auto &reporter = NetworkReporter::getInstance();
        reporter.reportDataReceived(
            state->inspectorRequestID, static_cast<int>(bytes.size()),
            static_cast<int>(bytes.size()));
        {
          std::lock_guard lock(state->mutex);
          state->receivedBytes += static_cast<std::int64_t>(bytes.size());
          if (state->callbacks.sendIncrementalUpdates && reporter.isDebuggingEnabled() &&
              state->inspectedBody.size() + bytes.size() <= maximumBufferedResponseBodyBytes) {
            state->inspectedBody.append(bytes.begin(), bytes.end());
          }
        }
        if (state->callbacks.sendIncrementalUpdates &&
            state->callbacks.onBodyIncremental) {
          return state->callbacks.onBodyIncremental(
              received, total,
              folly::IOBuf::copyBuffer(bytes.data(), bytes.size()));
        }
        if (state->callbacks.sendProgressUpdates &&
            state->callbacks.onBodyProgress) {
          state->callbacks.onBodyProgress(received, total);
        }
        std::lock_guard lock(state->mutex);
        if (state->responseBody.size() + bytes.size() >
            maximumBufferedResponseBodyBytes) {
          state->bufferingFailed = true;
          return 0;
        }
        state->responseBody.insert(
            state->responseBody.end(), bytes.begin(), bytes.end());
        return static_cast<std::int64_t>(bytes.size());
      },
      [state](const std::string &error, bool timedOut) {
        NetworkCallbacks callbacks;
        std::vector<std::uint8_t> responseBody;
        std::string inspectedBody;
        std::int64_t receivedBytes = 0;
        bool bufferingFailed = false;
        {
          std::lock_guard lock(state->mutex);
          if (state->completed) return;
          state->completed = true;
          callbacks = std::move(state->callbacks);
          responseBody = std::move(state->responseBody);
          inspectedBody = std::move(state->inspectedBody);
          receivedBytes = state->receivedBytes;
          bufferingFailed = state->bufferingFailed;
        }
        auto &reporter = NetworkReporter::getInstance();
        if (error.empty() && !timedOut && !bufferingFailed) {
          if (reporter.isDebuggingEnabled()) {
            reporter.storeResponseBody(
                state->inspectorRequestID,
                callbacks.sendIncrementalUpdates
                    ? std::string_view(inspectedBody)
                    : std::string_view(
                          reinterpret_cast<const char *>(responseBody.data()),
                          responseBody.size()),
                false);
          }
          reporter.reportResponseEnd(
              state->inspectorRequestID, static_cast<int>(receivedBytes));
        } else {
          reporter.reportRequestFailed(state->inspectorRequestID, false);
        }
        if (!bufferingFailed && error.empty() && callbacks.onBody &&
            !callbacks.sendIncrementalUpdates) {
          callbacks.onBody(folly::IOBuf::copyBuffer(
              responseBody.data(), responseBody.size()));
        }
        if (callbacks.onResponseComplete) {
          callbacks.onResponseComplete(
              bufferingFailed ? "response exceeded the buffered-body limit"
                              : error,
              timedOut);
        }
      }};
}

struct WebSocketCallbackState final {
  const std::string inspectorRequestID = nextInspectorRequestID();
  std::mutex mutex;
  facebook::react::IWebSocketClient::OnConnectCallback onConnect;
  facebook::react::IWebSocketClient::OnClosedCallback onClosed;
  facebook::react::IWebSocketClient::OnMessageCallback onMessage;
};

NetworkWebSocketCallbacks makeWebSocketCallbacks(
    const std::shared_ptr<WebSocketCallbackState> &state,
    const std::shared_ptr<NetworkTransportOwner> &transport,
    std::optional<std::int32_t> socketID) {
  std::weak_ptr<NetworkTransportOwner> weakTransport = transport;
  return NetworkWebSocketCallbacks{
      [state](bool connected, const std::string &error) {
        if (connected) {
          NetworkReporter::getInstance().reportWebSocketHandshakeResponseReceived(
              state->inspectorRequestID, 101, {});
        } else {
          NetworkReporter::getInstance().reportWebSocketClosed(state->inspectorRequestID);
        }
        facebook::react::IWebSocketClient::OnConnectCallback callback;
        {
          std::lock_guard lock(state->mutex);
          callback = state->onConnect;
        }
        if (callback) callback(connected, error);
      },
      [state](const std::string &message) {
        NetworkReporter::getInstance().reportWebSocketMessageReceived(
            state->inspectorRequestID, message, false);
        facebook::react::IWebSocketClient::OnMessageCallback callback;
        {
          std::lock_guard lock(state->mutex);
          callback = state->onMessage;
        }
        if (callback) callback(message);
      },
      [state, weakTransport, socketID](const NetworkBytes &bytes) {
        NetworkReporter::getInstance().reportWebSocketMessageReceived(
            state->inspectorRequestID, std::string(bytes.begin(), bytes.end()), true);
        if (socketID) {
          if (auto transport = weakTransport.lock()) {
            transport->didReceiveWebSocketBinary(*socketID, bytes);
          }
        }
      },
      [state](const std::string &reason) {
        NetworkReporter::getInstance().reportWebSocketClosed(state->inspectorRequestID);
        facebook::react::IWebSocketClient::OnClosedCallback callback;
        {
          std::lock_guard lock(state->mutex);
          callback = state->onClosed;
        }
        if (callback) callback(reason);
      }};
}

} // namespace

NetworkTransportOwner::NetworkTransportOwner(NetworkTransport value)
    : value_(std::move(value)) {}

const NetworkTransport &NetworkTransportOwner::value() const noexcept {
  return value_;
}

void NetworkTransportOwner::prepareWebSocket(
    std::int32_t id, BinaryHandler handler) {
  std::optional<PreparedWebSocket> replaced;
  {
    std::lock_guard lock(mutex_);
    replaced = std::move(preparedWebSocket_);
    preparedWebSocket_ = PreparedWebSocket{id, std::move(handler)};
  }
}

std::optional<std::int32_t>
NetworkTransportOwner::consumePreparedWebSocket() {
  std::optional<PreparedWebSocket> prepared;
  {
    std::lock_guard lock(mutex_);
    prepared = std::move(preparedWebSocket_);
    preparedWebSocket_.reset();
    if (prepared) {
      binaryHandlers_.insert_or_assign(
          prepared->id, std::move(prepared->handler));
    }
  }
  return prepared ? std::optional(prepared->id) : std::nullopt;
}

void NetworkTransportOwner::registerWebSocket(
    std::int32_t id, NetworkWebSocket socket) {
  std::optional<NetworkWebSocket> replaced;
  {
    std::lock_guard lock(mutex_);
    if (auto it = webSockets_.find(id); it != webSockets_.end()) {
      replaced.emplace(std::move(it->second));
      it->second = std::move(socket);
    } else {
      webSockets_.emplace(id, std::move(socket));
    }
  }
}

void NetworkTransportOwner::unregisterWebSocket(std::int32_t id) {
  std::optional<NetworkWebSocket> socket;
  BinaryHandler handler;
  {
    std::lock_guard lock(mutex_);
    if (auto it = webSockets_.find(id); it != webSockets_.end()) {
      socket.emplace(std::move(it->second));
      webSockets_.erase(it);
    }
    if (auto it = binaryHandlers_.find(id); it != binaryHandlers_.end()) {
      handler = std::move(it->second);
      binaryHandlers_.erase(it);
    }
  }
}

void NetworkTransportOwner::sendWebSocketBinary(
    std::int32_t id, const NetworkBytes &bytes) {
  std::optional<NetworkWebSocket> socket;
  {
    std::lock_guard lock(mutex_);
    if (auto it = webSockets_.find(id); it != webSockets_.end()) {
      socket.emplace(it->second);
    }
  }
  if (socket) socket->sendBinary(bytes);
}

void NetworkTransportOwner::didReceiveWebSocketBinary(
    std::int32_t id, const NetworkBytes &bytes) {
  BinaryHandler handler;
  {
    std::lock_guard lock(mutex_);
    if (auto it = binaryHandlers_.find(id); it != binaryHandlers_.end()) {
      handler = it->second;
    }
  }
  if (handler) handler(id, bytes);
}

std::shared_ptr<NetworkTransportOwner>
makeNetworkTransportOwner(NetworkTransport transport) {
  return std::make_shared<NetworkTransportOwner>(std::move(transport));
}

namespace {

class HTTPRequestToken final : public facebook::react::http::IRequestToken {
public:
  HTTPRequestToken(NetworkRequestToken token, std::shared_ptr<HTTPCallbackState> state)
      : token_(std::move(token)), state_(std::move(state)) {}
  ~HTTPRequestToken() override { cancel(); }
  void cancel() noexcept override {
    if (cancelled_.exchange(true)) return;
    bool reportCancellation = false;
    {
      std::lock_guard lock(state_->mutex);
      reportCancellation = !state_->completed;
    }
    token_.cancel();
    if (reportCancellation) {
      NetworkReporter::getInstance().reportRequestFailed(state_->inspectorRequestID, true);
    }
  }

private:
  NetworkRequestToken token_;
  std::shared_ptr<HTTPCallbackState> state_;
  std::atomic<bool> cancelled_{false};
};

class NetworkHTTPClient final : public facebook::react::IHttpClient {
public:
  explicit NetworkHTTPClient(std::shared_ptr<NetworkTransportOwner> transport)
      : transport_(std::move(transport)) {}

  std::unique_ptr<facebook::react::http::IRequestToken>
  sendRequest(NetworkCallbacks &&callbacks, const std::string &method,
              const std::string &url, const Headers &headers,
              const Body &body, std::uint32_t timeout,
              std::optional<std::string>) override {
    NetworkHTTPRequest request;
    request.method = method;
    request.url = url;
    request.timeoutMilliseconds = timeout;
    request.headers.reserve(headers.size());
    for (const auto &[name, value] : headers) {
      request.headers.push_back({name, value});
    }
    if (body.string) {
      request.bodyKind = NetworkRequestBodyKind::bytes;
      request.body.assign(body.string->begin(), body.string->end());
    } else if (body.base64) {
      request.bodyKind = NetworkRequestBodyKind::base64;
      request.body.assign(body.base64->begin(), body.base64->end());
    } else if (body.blob || body.formData) {
      request.bodyKind = NetworkRequestBodyKind::unsupported;
    }
    auto state = std::make_shared<HTTPCallbackState>(std::move(callbacks), url);
    auto &reporter = NetworkReporter::getInstance();
    auto requestHeaders = inspectorHeaders(headers);
    reporter.reportRequestStart(
        state->inspectorRequestID,
        {.url = url,
         .httpMethod = method,
         .headers = requestHeaders,
         .httpBody = body.string},
        static_cast<int>(request.body.size()),
        std::nullopt);
    reporter.reportConnectionTiming(state->inspectorRequestID, requestHeaders);
    auto token = transport_->value().startHTTPRequest(request, makeHTTPCallbacks(state));
    return std::make_unique<HTTPRequestToken>(std::move(token), std::move(state));
  }

private:
  std::shared_ptr<NetworkTransportOwner> transport_;
};

class NetworkWebSocketClient final : public facebook::react::IWebSocketClient {
public:
  explicit NetworkWebSocketClient(
      std::shared_ptr<NetworkTransportOwner> transport)
      : transport_(std::move(transport)),
        state_(std::make_shared<WebSocketCallbackState>()),
        socketID_(transport_->consumePreparedWebSocket()),
        socket_(transport_->value().createWebSocket(
            makeWebSocketCallbacks(state_, transport_, socketID_))) {
    if (socketID_) transport_->registerWebSocket(*socketID_, socket_);
  }

  ~NetworkWebSocketClient() override {
    if (socketID_) transport_->unregisterWebSocket(*socketID_);
    socket_.close("runtime shutdown");
  }

  void setOnClosedCallback(OnClosedCallback &&callback) noexcept override {
    std::lock_guard lock(state_->mutex);
    state_->onClosed = std::move(callback);
  }
  void setOnMessageCallback(OnMessageCallback &&callback) noexcept override {
    std::lock_guard lock(state_->mutex);
    state_->onMessage = std::move(callback);
  }
  void connect(const std::string &url,
               OnConnectCallback &&callback = nullptr) override {
    {
      std::lock_guard lock(state_->mutex);
      state_->onConnect = std::move(callback);
    }
    auto &reporter = NetworkReporter::getInstance();
    reporter.reportWebSocketCreated(state_->inspectorRequestID, url);
    reporter.reportWebSocketWillSendHandshakeRequest(state_->inspectorRequestID, {});
    socket_.connect(url);
  }
  void close(const std::string &reason) override { socket_.close(reason); }
  void send(const std::string &message) override {
    NetworkReporter::getInstance().reportWebSocketMessageSent(
        state_->inspectorRequestID, message, false);
    socket_.send(message);
  }
  void ping() override { socket_.ping(); }

private:
  std::shared_ptr<NetworkTransportOwner> transport_;
  std::shared_ptr<WebSocketCallbackState> state_;
  std::optional<std::int32_t> socketID_;
  NetworkWebSocket socket_;
};

} // namespace

std::unique_ptr<facebook::react::IHttpClient>
makeHttpClient(std::shared_ptr<NetworkTransportOwner> transport) {
  return std::make_unique<NetworkHTTPClient>(std::move(transport));
}

std::unique_ptr<facebook::react::IWebSocketClient>
makeWebSocketClient(std::shared_ptr<NetworkTransportOwner> transport) {
  return std::make_unique<NetworkWebSocketClient>(std::move(transport));
}

} // namespace nucleus::react
