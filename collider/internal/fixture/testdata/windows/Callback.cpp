#include "Callback.hpp"

static Callback stored;

void installCallback(Callback callback) noexcept {
  stored = std::move(callback);
}

std::string invokeCallback(std::string message) noexcept {
  return message + std::to_string(stored(37));
}

void clearCallback() noexcept { stored = nullptr; }
