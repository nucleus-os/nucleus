#include "NitroUpstreamTestSupport.h"

#include <NitroModules/HybridClassRegistry.hpp>
#include <NitroTest/NitroTestAutolinking.hpp>
#include <NitroTestExternal/NitroTestExternalAutolinking.hpp>
#include <TestRuntime.hpp>
#include <cstring>
#include <exception>
#include <mutex>
#include <string>
#include <vector>

char* NitroUpstreamTestRunCases(const char* bundle, const char* const* names, uint32_t count, uint32_t timeoutMs) {
  // Upstream's runner installs Nitro without a registry, so its runtimes read
  // the process's, which the fixtures' generated tables fill once.
  static std::once_flag registered;
  std::call_once(registered, [] {
    const auto& registry = margelo::nitro::HybridClassRegistry::shared();
    registry->registerHybridClasses(margelo::nitro::test::external::getHybridClasses());
    registry->registerHybridClasses(margelo::nitro::test::getHybridClasses());
  });

  std::string failure;
  try {
    std::vector<std::string> cases(names, names + count);
    failure = margelo::nitro::testing::runSuite(bundle, cases, timeoutMs);
  } catch (const std::exception& error) {
    failure = error.what();
  } catch (...) {
    failure = "Unknown native exception while running the JavaScript test.";
  }
  return failure.empty() ? nullptr : strdup(failure.c_str());
}
