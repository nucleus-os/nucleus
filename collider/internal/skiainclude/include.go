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

// Flags returns the -Xcc search-path arguments for the prebuilt tree at
// tree, in the order Skia's own build resolves them: the root, then src,
// then Skia's vendored Vulkan headers ahead of the memory allocator's, then
// Dawn's, then Skia's ICU. The prebuilt links that ICU, so its headers come ahead of the
// ones a platform installs: a consumer that found the platform's would
// compile against one ICU and link another, and fail where none is
// installed. A directory a platform's prebuilt does not carry is left out.
func Flags(tree string) []string {
	root := filepath.Join(tree, "include", "skia")
	var flags []string
	for _, directory := range []string{
		root,
		filepath.Join(root, "src"),
		filepath.Join(root, "include", "third_party", "vulkan"),
		filepath.Join(root, "src", "gpu", "vk", "vulkanmemoryallocator"),
		filepath.Join(root, "third_party", "externals", "vulkanmemoryallocator", "include"),
		filepath.Join(root, filepath.FromSlash(Dawn)),
		filepath.Join(root, filepath.FromSlash(ICU)),
	} {
		if info, err := os.Stat(directory); err == nil && info.IsDir() {
			flags = append(flags, "-Xcc", "-isystem", "-Xcc", directory)
		}
	}
	return flags
}
