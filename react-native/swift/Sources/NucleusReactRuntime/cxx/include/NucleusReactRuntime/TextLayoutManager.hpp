#pragma once

#include <functional>
#include <memory>

#include <NucleusReactRuntime/MountingObserver.hpp>

namespace facebook::react {
class ContextContainer;
class TextLayoutManager;
} // namespace facebook::react

namespace nucleus::react {

// A paragraph Fabric asks to measure, in the same description the mounted
// paragraph view draws.
struct TextMeasureRequest {
  AttributedParagraph paragraph;
  // The widest the paragraph may lay out; 0 when unconstrained.
  float maximumWidth;
};

struct TextMeasureResult {
  float width;
  float height;
};

using TextMeasureFunction =
    std::function<TextMeasureResult(const TextMeasureRequest &request)>;

std::shared_ptr<facebook::react::TextLayoutManager>
makeTextLayoutManager(
    TextMeasureFunction measure,
    std::shared_ptr<const facebook::react::ContextContainer> contextContainer) noexcept;

} // namespace nucleus::react
