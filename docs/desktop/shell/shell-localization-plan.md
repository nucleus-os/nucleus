# Shell localization plan

Status: active. Complete Phases 1 and 2 in [native shell completion](native-shell-completion-plan.md)
Phase 2, before the clock and launcher index. Resume at Phase 3 in
native shell completion Phase 4.

## Invariant

No view contains user-visible text. Every string is a key in a catalog,
resolved for the session's language with its placeholders and plural form.
Dates, times, numbers and units are formatted for the locale. Layout states
leading and trailing edges, and a right-to-left language mirrors them.

String lookup, plural selection and layout direction are BitmeadowUI
capabilities that applications on the SDK use the same way. They are public
`Bitmeadow` API: each lands with its doc comments and the SDK skill.

## Current state

Every shell string is an English literal. The clock follows the locale's
hour cycle and `.desktop` entries are read without their localized names.
BitmeadowUI's text layout knows paragraph direction; its views have no layout
direction.

## Phase 1 — Catalogs and lookup

Add the string catalog: one file per language keyed by identifier, with
named placeholders and the CLDR plural categories. Add lookup with a
fallback chain from the requested language through its base language to
English. Resolve the language from `shell.language`, else the locale
environment. Move every shell string into the English catalog.

Add a pseudo-locale that marks and lengthens every string.

Gate: a fixture renders every shell surface in the pseudo-locale and finds
no unmarked text and no truncation at the default sizes; a missing key
falls back to English and is reported once; plural selection matches CLDR
for languages with one, two, three and six forms.

## Phase 2 — Locale-aware formatting

Format dates, times, relative times, numbers, percentages, durations and
data sizes for the locale, including the first weekday and hour cycle.
Sort and search lists with locale collation and folding. Read localized
names, comments and keywords from `.desktop` entries, as
[launcher and clipboard](shell-launcher-and-clipboard-plan.md) Phase 1
requires.

Gate: fixtures compare formatted values against CLDR for a set of locales;
a search finds an accented name from its unaccented query; a language
change reformats every visible value.

## Phase 3 — Right-to-left layout

Add a layout direction to BitmeadowUI: leading and trailing edges in stack,
flex and grid layout, mirrored controls, scroll indicators and directional
glyphs, and text alignment that follows the direction. Bars and the dock
keep the physical edge and lanes their configuration states.

Gate: every shell surface is rendered in a right-to-left pseudo-locale and
compared with its mirrored left-to-right layout; focus traversal follows
the reading order; the accessibility tree reports the same order.

## Phase 4 — Translations

Validate each catalog against the English one: every key present,
placeholders identical and plural forms complete. Ship the first reviewed
translations and state how a contributor adds one. A change of
`shell.language` applies without a restart.

Gate: validation rejects a catalog with a missing placeholder or plural
form; switching language while panels are open retitles every surface and
keeps focus. Record the catalog rules in the
[BitmeadowUI API contract](../../frameworks/ui/bitmeadow-ui-api-contract.md).
