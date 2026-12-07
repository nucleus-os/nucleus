#include <NucleusReactRuntime/TextLayoutManager.hpp>

#include "ParagraphTranslation.hpp"

#include <react/renderer/attributedstring/AttributedStringBox.h>
#include <react/renderer/attributedstring/ParagraphAttributes.h>
#include <react/renderer/core/LayoutConstraints.h>
#include <react/renderer/core/LayoutPrimitives.h>
#include <react/renderer/graphics/Size.h>
#include <react/renderer/textlayoutmanager/TextLayoutContext.h>
#include <react/renderer/textlayoutmanager/TextLayoutManager.h>

#include <algorithm>
#include <cmath>
#include <memory>
#include <utility>

namespace nucleus::react {

namespace {

class SwiftTextLayoutManagerBridge final
    : public facebook::react::TextLayoutManager {
 public:
  SwiftTextLayoutManagerBridge(
      TextMeasureFunction measure,
      const std::shared_ptr<const facebook::react::ContextContainer>
          &contextContainer)
      : facebook::react::TextLayoutManager(contextContainer),
        measure_(std::move(measure)) {}

  facebook::react::TextMeasurement measure(
      const facebook::react::AttributedStringBox &attributedStringBox,
      const facebook::react::ParagraphAttributes &paragraphAttributes,
      const facebook::react::TextLayoutContext &,
      const facebook::react::LayoutConstraints &layoutConstraints) const override {
    TextMeasureRequest request{
        .paragraph = makeAttributedParagraph(
            attributedStringBox.getValue(), paragraphAttributes),
        .maximumWidth = 0,
    };
    const auto maxWidth = layoutConstraints.maximumSize.width;
    if (std::isfinite(maxWidth) && maxWidth > 0.0f) {
      request.maximumWidth = maxWidth;
    }
    const auto result = measure_(request);

    // Inline views take no space yet: each reports an empty frame.
    facebook::react::TextMeasurement::Attachments attachments;
    for (const auto &fragment : request.paragraph.fragments) {
      if (fragment.isAttachment) {
        attachments.push_back(facebook::react::TextMeasurement::Attachment{
            .frame = {.origin = {.x = 0, .y = 0}, .size = {.width = 0, .height = 0}},
            .isClipped = false,
        });
      }
    }
    return facebook::react::TextMeasurement{
        .size = layoutConstraints.clamp(facebook::react::Size{
            .width = std::ceil(std::max(0.0f, result.width)),
            .height = std::ceil(std::max(0.0f, result.height)),
        }),
        .attachments = std::move(attachments),
    };
  }

 private:
  TextMeasureFunction measure_;
};

} // namespace

std::shared_ptr<facebook::react::TextLayoutManager>
makeTextLayoutManager(
    TextMeasureFunction measure,
    std::shared_ptr<const facebook::react::ContextContainer> contextContainer) noexcept {
  if (!measure) {
    return {};
  }
  try {
    return std::make_shared<SwiftTextLayoutManagerBridge>(
        std::move(measure), contextContainer);
  } catch (...) {
    return {};
  }
}

} // namespace nucleus::react
