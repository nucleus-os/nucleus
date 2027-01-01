// Package sdklayout names the paths the SDK's producers and consumers agree
// on. It holds only those names, so it changes only with the layout.
package sdklayout

// ProcessorCheck is the symbol of the check every Linux program that links
// the SDK carries: on a processor below the one the SDK is compiled for it
// says so and exits.
const ProcessorCheck = "bitmeadow_requires_processor"

// VersionPlaceholder stands for the version in what is built before the
// version has a number: the manifest's download addresses and the
// documentation site's base path. The publisher fills it in.
const VersionPlaceholder = "BITMEADOW-SDK-VERSION"
