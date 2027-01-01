package sdk

import (
	"io"
	"os"
	"strconv"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/slang"
)

// A Platform is one slice of the SDK: what one role's SwiftPM evaluates, and
// the native binary that role builds.
type Platform struct {
	// Name names the slice; OS is the platform as os() names it, and
	// Platform as Collider's declarations do.
	Name, OS string
	Platform framework.Platform
	// Target is the binary target's name, and Bundle its directory.
	Target, Bundle string
}

// Platforms are the SDK's slices, and Slang the shader compiler the Linux
// one downloads beside its own binary.
var (
	Slang = Platform{Name: "linux", OS: "Linux", Platform: framework.Linux, Target: "slangc", Bundle: slang.Bundle}
	MacOS = Platform{
		Name: "macos", OS: "macOS", Platform: framework.MacOS,
		Target: "BitmeadowMacOS", Bundle: "BitmeadowMacOS.xcframework",
	}
	Windows = Platform{
		Name: "windows", OS: "Windows", Platform: framework.Windows,
		Target: "BitmeadowWindows", Bundle: "BitmeadowWindows.xcframework",
	}
	Linux = Platform{
		Name: "linux", OS: "Linux", Platform: framework.Linux,
		Target: "BitmeadowLinux", Bundle: "BitmeadowLinux.xcframework",
	}
)

// Asset is the file name of the platform's binary download.
func (platform Platform) Asset() string { return platform.Bundle + ".zip" }

// RemoteBinary declares the binary as SwiftPM downloads it from the
// version's release.
func (platform Platform) RemoteBinary(checksum string) string {
	return ".binaryTarget(name: " + strconv.Quote(platform.Target) + ", url: " + strconv.Quote(sdkformat.DownloadURL(platform.Asset())) +
		", checksum: " + strconv.Quote(checksum) + ")"
}

// LocalBinary declares an in-package binary for staged consumers.
func (platform Platform) LocalBinary() string {
	return ".binaryTarget(name: " + strconv.Quote(platform.Target) + ", path: " + strconv.Quote(platform.Bundle) + ")"
}

// PackageOutputs archives a staged snapshot and its individual downloads.
func PackageOutputs(pkg, assets, section string) (map[string]string, error) {
	outputs := map[string]string{"section": section}
	for slot, root := range map[string]string{"package": pkg, "assets": assets} {
		if err := archive.Write(root, root+".tar"); err != nil {
			return nil, err
		}
		outputs[slot] = root + ".tar"
	}
	return outputs, nil
}

// CopyFile copies a regular file into a fresh package staging directory.
func CopyFile(from, to string) error {
	input, err := os.Open(from)
	if err != nil {
		return err
	}
	defer input.Close()
	output, err := os.Create(to)
	if err != nil {
		return err
	}
	_, err = io.Copy(output, input)
	if closeErr := output.Close(); err == nil {
		err = closeErr
	}
	return err
}
