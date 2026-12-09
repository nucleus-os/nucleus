package framework

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/swiftbuild"
)

// toolchain is the role's swiftc and the flags every compile and link takes.
type toolchain struct {
	swiftc    string
	variables []string
	// target names the platform: the macOS target and SDK, or nothing on
	// Linux, whose toolchain targets its host.
	target []string
	// testing reaches Swift Testing's module, macros, and library.
	testing []string
	// isolated runs the role's commands in the sandbox.
	isolated bool
}

func newToolchain(ctx context.Context, owner, workspace string) (toolchain, error) {
	swift, variables, err := swiftbuild.Toolchain(owner, workspace)
	if err != nil {
		return toolchain{}, err
	}
	if owner == role.MacOS {
		query := func(args ...string) (string, error) {
			command := exec.CommandContext(ctx, "/usr/bin/xcrun", args...)
			command.Env = variables
			var stderr bytes.Buffer
			command.Stderr = &stderr
			output, err := command.Output()
			if err != nil {
				return "", fmt.Errorf("xcrun %s: %w: %s", strings.Join(args, " "), err, stderr.String())
			}
			return strings.TrimSpace(string(output)), nil
		}
		swiftc, err := query("--find", "swiftc")
		if err != nil {
			return toolchain{}, err
		}
		sdk, err := query("--sdk", "macosx", "--show-sdk-path")
		if err != nil {
			return toolchain{}, err
		}
		platform, err := query("--sdk", "macosx", "--show-sdk-platform-path")
		if err != nil {
			return toolchain{}, err
		}
		frameworks := filepath.Join(platform, "Developer", "Library", "Frameworks")
		libraries := filepath.Join(platform, "Developer", "usr", "lib")
		return toolchain{
			swiftc:    swiftc,
			variables: variables,
			target:    []string{"-target", "arm64-apple-macos27", "-sdk", sdk},
			testing: []string{
				"-F", frameworks, "-plugin-path", plugins(swiftc),
				"-Xlinker", "-rpath", "-Xlinker", frameworks, "-Xlinker", "-rpath", "-Xlinker", libraries,
			},
		}, nil
	}
	swiftc := filepath.Join(filepath.Dir(swift), "swiftc")
	runtime := filepath.Join(filepath.Dir(filepath.Dir(swift)), "lib", "swift", "linux")
	return toolchain{
		swiftc:    swiftc,
		variables: variables,
		testing:   []string{"-plugin-path", plugins(swiftc), "-Xlinker", "-rpath", "-Xlinker", runtime},
		isolated:  true,
	}, nil
}

// plugins is the directory of Swift Testing's macro plugin, which the
// compiler's default plugin path does not search.
func plugins(swiftc string) string {
	return filepath.Join(filepath.Dir(filepath.Dir(swiftc)), "lib", "swift", "host", "plugins", "testing")
}

// languageFlags are the settings every Nucleus module compiles with.
func languageFlags(configuration Configuration, workspace string) []string {
	flags := []string{
		"-swift-version", "6", "-package-name", "Nucleus",
		"-strict-memory-safety", "-warnings-as-errors", "-Werror", "StrictLanguageFeatures",
		"-g", "-debug-prefix-map", workspace + "=.",
		// Clients in the package load a framework's package interface,
		// which reaches its package declarations; the compiler loads it
		// only behind this flag.
		"-Xfrontend", "-experimental-package-interface-load",
	}
	flags = append(flags, configuration.Flags...)
	if configuration.Sanitizer != "" {
		flags = append(flags, "-sanitize="+configuration.Sanitizer)
	}
	return flags
}

// libraryName is a framework's shared library file on owner.
func libraryName(name, owner string) string {
	if owner == role.MacOS {
		return "lib" + name + ".dylib"
	}
	return "lib" + name + ".so"
}

// swiftFiles lists a directory's Swift sources, sorted.
func swiftFiles(directory string) ([]string, error) {
	var files []string
	err := filepath.WalkDir(directory, func(path string, entry os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if !entry.IsDir() && filepath.Ext(path) == ".swift" {
			files = append(files, path)
		}
		return nil
	})
	if err == nil && len(files) == 0 {
		err = fmt.Errorf("%s has no Swift sources", directory)
	}
	return files, err
}
