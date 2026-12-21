// Package androidlink selects the shared Swift and NDK runtime for arm64 APKs.
package androidlink

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
)

// SharedLink selects the pinned Swift and NDK runtimes for an Android shared library.
func SharedLink(sdkRoot, ndk, ndkTree, triple, output, linkMap string) ([]string, error) {
	swiftResources := filepath.Join(sdkRoot, "swift-resources", "usr", "lib", "swift-aarch64")
	// Link with the NDK's compiler runtime and linker, matching the
	// Android Swift SDK package build.
	const prebuilt = "toolchains/llvm/prebuilt/linux-x86_64"
	llvm := filepath.Join(ndk, prebuilt)
	resources, err := filepath.Glob(filepath.Join(ndkTree, prebuilt, "lib", "clang", "*"))
	if err != nil || len(resources) != 1 {
		return nil, fmt.Errorf("expected one Clang resource directory under the NDK's %s/lib/clang, found %v", prebuilt, resources)
	}
	link := []string{"-Xlinker", "-Map=" + linkMap, "-target", triple, "-emit-library",
		"-sysroot", filepath.Join(llvm, "sysroot"), "-resource-dir", swiftResources,
		"-Xclang-linker", "-resource-dir", "-Xclang-linker", filepath.Join(llvm, "lib", "clang", filepath.Base(resources[0])),
		"-use-ld=lld", "-ld-path=" + filepath.Join(llvm, "bin", "ld.lld"),
		"-Xlinker", "--gc-sections", "-Xlinker", "-rpath", "-Xlinker", "$ORIGIN",
		"-Xlinker", "-z", "-Xlinker", "max-page-size=16384", "-Xlinker", "-soname", "-Xlinker", filepath.Base(output),
		"-o", output}
	return link, nil
}

// CheckLinkMap rejects static Swift runtime members before debug symbols are stripped.
func CheckLinkMap(path string) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	if len(data) == 0 || bytes.Contains(data, []byte("libswiftCore.a(")) || bytes.Contains(data, []byte("libswift_Concurrency.a(")) {
		return fmt.Errorf("expected shared Swift runtime in %s", path)
	}
	return nil
}
