// Links a Hermes tree as an embedder does and runs JavaScript in each form
// the tree's compilers produce: source, hermesc's bytecode, and a unit
// shermes compiled to native code. It then runs a script over ECMA-402 and
// requires the output every role prints.
//
// Usage: consumer BYTECODE RELEASE-VERSION INTL-SCRIPT INTL-EXPECTED

#include <hermes/hermes.h>
#include <jsi/jsi.h>

#include <cstdio>
#include <exception>
#include <fstream>
#include <iterator>
#include <memory>
#include <string>

extern "C" SHUnit *sh_export_unit(void);

namespace jsi = facebook::jsi;

namespace {

int failures = 0;

void expect(bool passed, const std::string &what) {
  if (!passed) {
    std::fprintf(stderr, "failed: %s\n", what.c_str());
    failures++;
  }
}

std::string text(jsi::Runtime &runtime, const char *source) {
  return runtime
      .evaluateJavaScript(std::make_shared<jsi::StringBuffer>(source), "expression.js")
      .asString(runtime)
      .utf8(runtime);
}

std::string read(const char *path) {
  std::ifstream file(path, std::ios::binary);
  return std::string((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());
}

void run(const char *bytecodePath, const std::string &release, const char *intlPath,
         const char *expectedPath) {
  auto runtime = facebook::hermes::makeHermesRuntime();
  auto *root = jsi::castInterface<facebook::hermes::IHermesRootAPI>(
      facebook::hermes::makeHermesRootAPI());

  auto sum = runtime->evaluateJavaScript(
      std::make_shared<jsi::StringBuffer>("[1, 2, 3].reduce((a, b) => a + b)"), "source.js");
  expect(sum.asNumber() == 6, "source evaluates");

  std::string bytecode = read(bytecodePath);
  expect(
      root->isHermesBytecode(
          reinterpret_cast<const uint8_t *>(bytecode.data()), bytecode.size()),
      "hermesc's output is bytecode of this runtime");
  runtime->evaluateJavaScript(std::make_shared<jsi::StringBuffer>(bytecode), "bytecode.hbc");
  auto product =
      runtime->global().getPropertyAsFunction(*runtime, "fromBytecode").call(*runtime, 6, 7);
  expect(product.asNumber() == 43, "a bytecode function returns its value");

  runtime->evaluateSHUnit(sh_export_unit);
  auto greeting = runtime->global()
      .getPropertyAsFunction(*runtime, "fromUnit")
      .call(*runtime, jsi::String::createFromUtf8(*runtime, "native"));
  expect(
      greeting.asString(*runtime).utf8(*runtime) == "compiled native",
      "a native unit's function returns its value");

  auto reported =
      text(*runtime, "HermesInternal.getRuntimeProperties()['OSS Release Version']");
  expect(reported == release, "the runtime reports release " + release + ", not " + reported);
  expect(
      text(*runtime, "String(HermesInternal.getRuntimeProperties()['Static Hermes'])") == "true",
      "the runtime is Static Hermes");

  std::string script = read(intlPath);
  std::string printed = text(*runtime, script.c_str()) + "\n";
  std::string expected = read(expectedPath);
  expect(
      !expected.empty() && printed == expected,
      "Intl prints\n" + printed + "and every role prints\n" + expected);
}

}  // namespace

int main(int argc, char **argv) {
  if (argc != 5) {
    std::fprintf(stderr, "usage: consumer BYTECODE RELEASE-VERSION INTL-SCRIPT INTL-EXPECTED\n");
    return 2;
  }
  try {
    run(argv[1], argv[2], argv[3], argv[4]);
  } catch (const std::exception &error) {
    std::fprintf(stderr, "failed: %s\n", error.what());
    return 1;
  }
  return failures == 0 ? 0 : 1;
}
