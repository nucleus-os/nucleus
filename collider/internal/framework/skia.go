package framework

import (
	"path/filepath"
	"slices"
)

// SkiaUnit is the shared library that holds Skia once for every module
// that uses it.
const SkiaUnit = "BitmeadowSkia"

// skiaCore are the Skia prebuilt's own libraries.
var skiaCore = []string{"skia", "skshaper", "skparagraph", "skunicode_core", "skunicode_icu", "svg", "skcms", "skresources"}

// skiaWhole is the archive the unit loads whole. Each of the prebuilt's
// archives carries every object it depends on, so loading two whole would
// define their shared objects twice; the others load what the unit's
// members reach.
const skiaWhole = "skia"

// skiaThirdParty are the prebuilt's third-party libraries, linked as Skia
// needs them.
var skiaThirdParty = []string{
	"harfbuzz", "icu", "png", "jpeg", "jpeg12", "jpeg16", "webp", "webp_sse41",
	"expat", "zlib", "wuffs", "dng_sdk", "piex",
}

// skiaWindowsThirdParty are the third-party libraries of the Windows
// prebuilt, which reads raw images without the DNG SDK.
var skiaWindowsThirdParty = []string{
	"harfbuzz", "icu", "libpng", "libjpeg", "libjpeg12", "libjpeg16", "libwebp", "libwebp_sse41",
	"expat", "zlib", "wuffs",
}

func libraries(names []string) []string {
	flags := make([]string, len(names))
	for i, name := range names {
		flags[i] = "-l" + name
	}
	return flags
}

// skiaLink links the Skia unit against the prebuilt's libraries in lib
// and the system libraries Skia's backends use. Skia's own libraries load
// whole, so whatever Skia symbol a client of the unit reaches, the unit
// defines it once.
func skiaLink(platform Platform, lib string) []string {
	if platform == Windows {
		// A Windows program links Skia into itself, and lld-link searches
		// every archive until nothing new resolves, so their order is free
		// and each object loads once. Skia's module archives repeat the core
		// objects they depend on, which a whole load would define twice.
		// Windows names some archives with a lib prefix.
		var flags []string
		for _, name := range append(append([]string{skiaWhole}, others()...), skiaWindowsThirdParty...) {
			flags = append(flags, filepath.Join(lib, name+".lib"))
		}
		return append(flags, SkiaSystemLink(platform)...)
	}
	if platform == MacOS || platform.mobileApple() {
		flags := []string{"-Xlinker", "-force_load", "-Xlinker", filepath.Join(lib, "lib"+skiaWhole+".a"), "-L", lib}
		return append(append(append(flags, libraries(others())...), libraries(skiaThirdParty)...), SkiaSystemLink(platform)...)
	}
	flags := []string{"-L", lib, "-Xlinker", "--whole-archive", "-l" + skiaWhole, "-Xlinker", "--no-whole-archive", "-Xlinker", "--start-group"}
	flags = append(append(append(flags, libraries(others())...), "-lfreetype2"), libraries(skiaThirdParty)...)
	return append(append(flags, "-Xlinker", "--end-group"), SkiaSystemLink(platform)...)
}

// SkiaSystemLink is the system libraries and frameworks Skia's backends call
// on platform, which whatever links Skia, a framework or an SDK client,
// links too.
func SkiaSystemLink(platform Platform) []string {
	if platform == Windows {
		var flags []string
		for _, name := range []string{"vulkan", "dwrite", "user32", "gdi32", "ole32", "advapi32"} {
			flags = append(flags, "-Xlinker", "/defaultlib:"+name+".lib")
		}
		// An application must start, and report the missing API itself, on a
		// computer without a Vulkan driver.
		return append(flags, "-Xlinker", "/defaultlib:delayimp.lib", "-Xlinker", "/delayload:vulkan-1.dll")
	}
	if platform.mobileApple() {
		return []string{"-framework", "Metal", "-framework", "Foundation", "-framework", "CoreFoundation", "-framework", "CoreGraphics", "-framework", "CoreText", "-framework", "ImageIO", "-framework", "UIKit"}
	}
	if platform == MacOS {
		return []string{"-framework", "Metal", "-framework", "Foundation", "-framework", "CoreFoundation",
			"-framework", "CoreGraphics", "-framework", "CoreText", "-framework", "ApplicationServices",
			"-framework", "AppKit"}
	}
	return []string{"-lvulkan", "-lfontconfig", "-lfreetype", "-lz", "-ldl", "-lpthread", "-lm"}
}

func others() []string {
	var names []string
	for _, name := range skiaCore {
		if name != skiaWhole {
			names = append(names, name)
		}
	}
	return names
}

// SkiaPackageLink is what a SwiftPM package's Skia target links on Android,
// where SwiftPM builds the host: Skia's archives as one group, which
// resolves their references to one another in any order, and the system
// libraries they use. Every flag passes through -Xlinker, since swiftc
// moves plain -l options ahead of the group.
func SkiaPackageLink() []string {
	var flags []string
	for _, name := range append(append(slices.Clone(skiaCore), "freetype2"), skiaThirdParty...) {
		flags = append(flags, "-Xlinker", "-l"+name)
	}
	flags = append(append([]string{"-Xlinker", "--start-group"}, flags...), "-Xlinker", "--end-group")
	return append(flags, "-lvulkan", "-landroid", "-llog", "-lz", "-ldl", "-lm")
}
