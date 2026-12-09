// Package swiftbuild prepares SwiftPM invocations of the root package on a
// role: the toolchain and its environment, and the flags that reach the Skia
// prebuilt and the toolchain's own headers.
package swiftbuild

import (
	"os"
	"os/exec"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/skiainclude"
)

// Toolchain returns the swift owner builds with and the environment it runs
// in: Xcode's on macOS, the swift on PATH, which setup checks, on Linux.
func Toolchain(owner, workspace string) (string, []string, error) {
	variables := []string{"HOME=" + os.Getenv("HOME")}
	if temporary, ok := os.LookupEnv("TMPDIR"); ok {
		variables = append(variables, "TMPDIR="+temporary)
	}
	if owner == role.MacOS {
		if developer, ok := os.LookupEnv("DEVELOPER_DIR"); ok {
			variables = append(variables, "DEVELOPER_DIR="+developer)
		}
		return "/usr/bin/swift", append(variables, "PATH=/usr/bin:/bin"), nil
	}
	swift, err := exec.LookPath("swift")
	if err != nil {
		return "", nil, err
	}
	// The compositor's system libraries resolve through the checkout's
	// pkg-config aggregates.
	return swift, append(variables,
		"PATH="+filepath.Dir(swift)+":/usr/bin:/bin",
		"PKG_CONFIG_PATH="+filepath.Join(workspace, "swift-sdk", "pkgconfig"),
	), nil
}

// Platform is SwiftPM's name for owner's platform in dependency conditions.
func Platform(owner string) string {
	if owner == role.MacOS {
		return "macos"
	}
	return "linux"
}

// NativeFlags put the Skia prebuilt at skia on the compiler's and linker's
// paths and, on Linux, the toolchain's include directory, since C and C++
// targets import <swift/bridging>, which ships there rather than on the
// system include path.
func NativeFlags(owner, swift, skia string) []string {
	flags := append(skiainclude.Flags(skia), "-Xlinker", "-L"+filepath.Join(skia, "lib"))
	if owner == role.Linux {
		include := filepath.Join(filepath.Dir(filepath.Dir(swift)), "include")
		flags = append(flags, "-Xcc", "-I"+include, "-Xcxx", "-I"+include)
	}
	return flags
}

// SanitizerFlags are the link flags a sanitized build needs beyond
// SwiftPM's --sanitize: UBSan's handlers come from the toolchain's
// libubsan, which swiftc does not link for -sanitize=undefined.
func SanitizerFlags(sanitizer string) []string {
	if sanitizer == "undefined" {
		return []string{"-Xlinker", "-lubsan"}
	}
	return nil
}
