package sdk

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/notices"
	"github.com/nucleus-os/nucleus/collider/internal/sdklayout"
	"github.com/nucleus-os/nucleus/collider/internal/slang"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/sdk"

// Repository is the GitHub repository the SDK publishes to; its releases
// hold each platform's binary.
const Repository = "nucleus-os/nucleus-sdk"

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
// one downloads beside its own binary. Skia is the binary the
// documentation's sources link, which no slice ships.
var (
	Skia = Platform{
		Name: "macos", OS: "macOS", Platform: framework.MacOS,
		Target: "NucleusSkia", Bundle: sdklayout.SkiaXCFramework,
	}
	Slang = Platform{Name: "linux", OS: "Linux", Platform: framework.Linux, Target: "slangc", Bundle: slang.Bundle}
	MacOS = Platform{
		Name: "macos", OS: "macOS", Platform: framework.MacOS,
		Target: "NucleusMacOS", Bundle: "NucleusMacOS.xcframework",
	}
	Windows = Platform{
		Name: "windows", OS: "Windows", Platform: framework.Windows,
		Target: "NucleusWindows", Bundle: "NucleusWindows.xcframework",
	}
	Linux = Platform{
		Name: "linux", OS: "Linux", Platform: framework.Linux,
		Target: "NucleusLinux", Bundle: "NucleusLinux.xcframework",
	}
)

// MacOSSkia produces the macOS Skia binary the documentation's sources
// compile against.
const MacOSSkia = "sdk.skia-framework.macos"

// Asset is the file name of the platform's binary download.
func (platform Platform) Asset() string { return platform.Bundle + ".zip" }

// DownloadURL is where SwiftPM downloads a file a version names: that
// version's own GitHub release. The publisher knows the version and fills it
// in for the placeholder.
func DownloadURL(asset string) string {
	return "https://github.com/" + Repository + "/releases/download/" + sdklayout.VersionPlaceholder + "/" + asset
}

// RemoteBinary declares the binary as SwiftPM downloads it from the
// version's release.
func (platform Platform) RemoteBinary(checksum string) string {
	return ".binaryTarget(name: " + strconv.Quote(platform.Target) + ", url: " + strconv.Quote(DownloadURL(platform.Asset())) +
		", checksum: " + strconv.Quote(checksum) + ")"
}

// LocalBinary declares an in-package binary for staged consumers.
func (platform Platform) LocalBinary() string {
	return ".binaryTarget(name: " + strconv.Quote(platform.Target) + ", path: " + strconv.Quote(platform.Bundle) + ")"
}

// DocumentationSources assembles the macOS SDK as a source package, which
// DocC reads. No SDK ships it. It reads no tools, so any host derives the
// same bytes.
func DocumentationSources(graph framework.Graph, name string) task.Task {
	sources := func(ctx context.Context, env *task.Env) (SourcePackage, error) {
		products := Products(graph, MacOS.Platform)
		if err := notices.CheckSDK(env.Workspace, graph, MacOS.Platform, products); err != nil {
			return SourcePackage{}, err
		}
		return ResolveSourcePackage(ctx, env.Workspace, graph, MacOS.Platform, products, []string{PackageFiles})
	}
	return task.Task{
		Name: name, Needs: []string{MacOSSkia},
		Recipe:  recipe,
		Outputs: []string{"package"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			source, err := sources(ctx, env)
			if err != nil {
				return identity.Inputs{}, err
			}
			terms, err := identity.GitSources(ctx, env.Workspace, notices.Inputs(notices.SDK))
			if err != nil {
				return identity.Inputs{}, err
			}
			binary, err := env.Digest(MacOSSkia, "framework")
			if err != nil {
				return identity.Inputs{}, err
			}
			section, err := section(graph, Skia)
			return identity.Inputs{Arguments: []string{section}, Sources: append(source.Sources, terms...), Consumed: map[string]string{"binary": binary}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			source, err := sources(ctx, env)
			if err != nil {
				return nil, err
			}
			binary, err := env.Fetch(ctx, MacOSSkia, "framework")
			if err != nil {
				return nil, err
			}
			pkg := filepath.Join(directory, "package")
			section, err := section(graph, Skia)
			if err != nil {
				return nil, err
			}
			if err := source.Stage(pkg, []byte(Manifest([]Part{{OS: MacOS.OS, Section: section}}))); err != nil {
				return nil, err
			}
			if err := notices.Install(env.Workspace, pkg, notices.SDK); err != nil {
				return nil, err
			}
			staging := filepath.Join(directory, "binary")
			if err := archive.Extract(binary, staging); err != nil {
				return nil, fmt.Errorf("unpack %s: %w", Skia.Bundle, err)
			}
			if err := os.Rename(filepath.Join(staging, Skia.Bundle), filepath.Join(pkg, Skia.Bundle)); err != nil {
				return nil, err
			}
			output := pkg + ".tar"
			return map[string]string{"package": output}, archive.Write(pkg, output)
		},
	}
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

// SHA256File returns the checksum SwiftPM uses for a downloaded archive.
func SHA256File(path string) (string, error) {
	file, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer file.Close()
	hash := sha256.New()
	if _, err := io.Copy(hash, file); err != nil {
		return "", err
	}
	return hex.EncodeToString(hash.Sum(nil)), nil
}
