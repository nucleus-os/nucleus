// Package skiainclude names the header search paths a Skia prebuilt's
// consumers compile against.
package skiainclude

import (
	"os"
	"path/filepath"
)

// ICU is the directory of Skia's ICU headers under a prebuilt's Skia root.
// They include one another as unicode/NAME.
const ICU = "third_party/externals/icu/source/common"

// Dawn is the directory of Dawn's headers, its own and those its build
// generates, under a Windows prebuilt's Skia root.
const Dawn = "third_party/externals/dawn/include"

// Directories are the search paths inside a prebuilt's tree, in the order
// Skia's own build resolves them: the root, then src, then Skia's vendored
// Vulkan headers ahead of the memory allocator's, then Dawn's, then Skia's
// ICU. The prebuilt links that ICU, so its headers come ahead of the ones a
// platform installs: a consumer that found the platform's would compile
// against one ICU and link another, and fail where none is installed. A
// platform's prebuilt does not carry them all.
var Directories = []string{
	"include/skia",
	"include/skia/src",
	"include/skia/include/third_party/vulkan",
	"include/skia/src/gpu/vk/vulkanmemoryallocator",
	"include/skia/third_party/externals/vulkanmemoryallocator/include",
	"include/skia/" + Dawn,
	"include/skia/" + ICU,
}

// Flags returns the -Xcc search-path arguments for those of Directories that
// the prebuilt tree at tree carries.
func Flags(tree string) []string {
	var flags []string
	for _, name := range Directories {
		directory := filepath.Join(tree, filepath.FromSlash(name))
		if info, err := os.Stat(directory); err == nil && info.IsDir() {
			flags = append(flags, "-Xcc", "-isystem", "-Xcc", directory)
		}
	}
	return flags
}
