#pragma once
#include <functional>
#include <string>

#ifdef BUILD_PROBE
#define PROBE_API __declspec(dllexport)
#else
#define PROBE_API __declspec(dllimport)
#endif

using Callback = std::function<int(int)>;
PROBE_API void installCallback(Callback callback) noexcept;
PROBE_API std::string invokeCallback(std::string message) noexcept;
PROBE_API void clearCallback() noexcept;
