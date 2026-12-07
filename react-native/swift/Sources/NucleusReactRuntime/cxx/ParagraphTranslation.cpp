#include "ParagraphTranslation.hpp"

#include <react/renderer/graphics/Color.h>

#include <algorithm>
#include <cmath>
#include <utility>

namespace nucleus::react {

namespace {

std::optional<Color> colorValue(const facebook::react::SharedColor &color) {
  if (!color) {
    return std::nullopt;
  }
  const auto components = facebook::react::colorComponentsFromColor(color);
  return Color{
      .red = components.red,
      .green = components.green,
      .blue = components.blue,
      .alpha = components.alpha,
  };
}

TextAlignment alignmentValue(facebook::react::TextAlignment alignment) {
  switch (alignment) {
    case facebook::react::TextAlignment::Left:
      return TextAlignment::Left;
    case facebook::react::TextAlignment::Center:
      return TextAlignment::Center;
    case facebook::react::TextAlignment::Right:
      return TextAlignment::Right;
    case facebook::react::TextAlignment::Justified:
      return TextAlignment::Justified;
    case facebook::react::TextAlignment::Natural:
    default:
      return TextAlignment::Natural;
  }
}

EllipsizeMode ellipsizeValue(facebook::react::EllipsizeMode mode) {
  switch (mode) {
    case facebook::react::EllipsizeMode::Clip:
      return EllipsizeMode::Clip;
    case facebook::react::EllipsizeMode::Head:
      return EllipsizeMode::Head;
    case facebook::react::EllipsizeMode::Middle:
      return EllipsizeMode::Middle;
    case facebook::react::EllipsizeMode::Tail:
    default:
      return EllipsizeMode::Tail;
  }
}

float finiteOr(float value, float fallback) {
  return std::isfinite(value) ? value : fallback;
}

} // namespace

TextFragment makeTextFragment(const facebook::react::TextAttributes &attributes) {
  TextFragment out{};
  out.tag = 0;
  out.isAttachment = false;
  out.fontFamily = attributes.fontFamily;
  const auto fontSize = finiteOr(attributes.fontSize, 0.0f);
  out.fontSize = fontSize > 0.0f ? fontSize : 14.0f;
  out.fontWeight =
      attributes.fontWeight.has_value() ? static_cast<int>(*attributes.fontWeight) : 400;
  out.italic = attributes.fontStyle.has_value() &&
      *attributes.fontStyle != facebook::react::FontStyle::Normal;
  out.color = colorValue(attributes.foregroundColor);
  out.backgroundColor = colorValue(attributes.backgroundColor);
  out.letterSpacing = finiteOr(attributes.letterSpacing, 0.0f);
  out.lineHeight = std::max(0.0f, finiteOr(attributes.lineHeight, 0.0f));
  out.underline = false;
  out.strikethrough = false;
  if (attributes.textDecorationLineType.has_value()) {
    using Line = facebook::react::TextDecorationLineType;
    const auto line = *attributes.textDecorationLineType;
    out.underline = line == Line::Underline || line == Line::UnderlineStrikethrough;
    out.strikethrough = line == Line::Strikethrough || line == Line::UnderlineStrikethrough;
  }
  out.decorationColor = colorValue(attributes.textDecorationColor);
  return out;
}

AttributedParagraph makeAttributedParagraph(
    const facebook::react::AttributedString &attributedString,
    const facebook::react::ParagraphAttributes &paragraphAttributes) {
  AttributedParagraph paragraph{};
  paragraph.maximumNumberOfLines = std::max(0, paragraphAttributes.maximumNumberOfLines);
  paragraph.ellipsizeMode = ellipsizeValue(paragraphAttributes.ellipsizeMode);
  paragraph.alignment = TextAlignment::Natural;
  paragraph.selectable = false;
  bool aligned = false;
  for (const auto &fragment : attributedString.getFragments()) {
    const auto &attributes = fragment.textAttributes;
    if (!aligned && attributes.alignment.has_value()) {
      paragraph.alignment = alignmentValue(*attributes.alignment);
      aligned = true;
    }
    auto out = makeTextFragment(attributes);
    out.isAttachment = fragment.isAttachment();
    if (!out.isAttachment) {
      out.text = fragment.string;
    }
    out.tag = static_cast<std::int32_t>(fragment.parentShadowView.tag);
    paragraph.fragments.push_back(std::move(out));
  }
  return paragraph;
}

} // namespace nucleus::react
