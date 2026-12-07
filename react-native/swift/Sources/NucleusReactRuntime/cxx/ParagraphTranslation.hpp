#pragma once

#include <NucleusReactRuntime/MountingObserver.hpp>

#include <react/renderer/attributedstring/AttributedString.h>
#include <react/renderer/attributedstring/ParagraphAttributes.h>

namespace nucleus::react {

// React Native's attributed string as one paragraph description. It is the
// single translation of a paragraph's text attributes: the text layout manager
// measures what it returns and the mounted paragraph view draws it, so the two
// lay the paragraph out alike.
// One run's attributes, as the paragraph description carries them.
TextFragment makeTextFragment(const facebook::react::TextAttributes &attributes);

AttributedParagraph makeAttributedParagraph(
    const facebook::react::AttributedString &attributedString,
    const facebook::react::ParagraphAttributes &paragraphAttributes);

} // namespace nucleus::react
