package sdk

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"maps"
	"os"
	"path/filepath"
	"slices"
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
	// Binary produces the native Skia binary, a tar or a zip of Bundle.
	Binary string
	// Target is the binary target's name, and Bundle its directory.
	Target, Bundle string
}

// Platforms are the SDK's slices.
var (
	Slang = Platform{Name: "linux", OS: "Linux", Platform: framework.Linux, Binary: slang.Linux, Target: "slangc", Bundle: slang.Bundle}
	MacOS = Platform{
		Name: "macos", OS: "macOS", Platform: framework.MacOS, Binary: "sdk.skia-framework.macos",
		Target: "NucleusSkia", Bundle: sdklayout.SkiaXCFramework,
	}
	Linux = Platform{
		Name: "linux", OS: "Linux", Platform: framework.Linux, Binary: "sdk.skia-bundle.linux",
		Target: "NucleusSkiaLinux", Bundle: sdklayout.LinuxSkiaBundle,
	}
)

// binarySlot is the output of the platform's binary task.
func (platform Platform) binarySlot() string {
	if platform == MacOS {
		return "framework"
	}
	return "zip"
}

// Asset is the file name of the platform's binary download.
func (platform Platform) Asset() string { return platform.Bundle + ".zip" }

// AssetTag names the one GitHub release that holds every binary of a
// platform's package, given each download's checksum by its file name. Two
// packages with the same binaries share the release.
func (platform Platform) AssetTag(checksums map[string]string) string {
	hash := sha256.New()
	for _, name := range slices.Sorted(maps.Keys(checksums)) {
		fmt.Fprintf(hash, "%s  %s\n", checksums[name], name)
	}
	return "binaries-" + platform.Name + "-" + hex.EncodeToString(hash.Sum(nil))
}

// RemoteBinary declares the binary as SwiftPM downloads it from the release
// tag names.
func (platform Platform) RemoteBinary(tag, checksum string) string {
	url := "https://github.com/" + Repository + "/releases/download/" + tag + "/" + platform.Asset()
	return ".binaryTarget(name: " + strconv.Quote(platform.Target) + ", url: " + strconv.Quote(url) +
		", checksum: " + strconv.Quote(checksum) + ")"
}

// LocalBinary declares an in-package binary for staged consumers.
func (platform Platform) LocalBinary() string {
	return ".binaryTarget(name: " + strconv.Quote(platform.Target) + ", path: " + strconv.Quote(platform.Bundle) + ")"
}

// Slice assembles the platform's SDK package from Collider's declarations,
// the sources they reach, and its binary. It reads no tools, so any host
// derives the same bytes. Its outputs are the package with the binary in
// place, as a consumer of an unpublished build resolves it; the binary's
// download; and the platform's manifest section as the release declares it.
func Slice(graph framework.Graph, name string, platform Platform) task.Task {
	needs := []string{platform.Binary}
	localBinary := platform.LocalBinary()
	if platform == Linux {
		needs = append(needs, slang.Linux)
		localBinary += ", " + Slang.LocalBinary()
	}
	return task.Task{
		Name: name, Needs: needs,
		Recipe:  recipe,
		Outputs: []string{"package", "assets", "section"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			source, err := platform.sources(ctx, env, graph)
			if err != nil {
				return identity.Inputs{}, err
			}
			terms, err := identity.GitSources(ctx, env.Workspace, notices.Inputs(notices.SDK))
			if err != nil {
				return identity.Inputs{}, err
			}
			consumed := make(map[string]string)
			if consumed["binary"], err = env.Digest(platform.Binary, platform.binarySlot()); err != nil {
				return identity.Inputs{}, err
			}
			if platform == Linux {
				if consumed["slang"], err = env.Digest(slang.Linux, "archive"); err != nil {
					return identity.Inputs{}, err
				}
			}
			section, err := Section(graph, platform.Platform, localBinary)
			return identity.Inputs{Arguments: []string{platform.Name, section}, Sources: append(source.Sources, terms...), Consumed: consumed}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			source, err := platform.sources(ctx, env, graph)
			if err != nil {
				return nil, err
			}
			binary, err := env.Fetch(ctx, platform.Binary, platform.binarySlot())
			if err != nil {
				return nil, err
			}
			pkg := filepath.Join(directory, "package")
			local, err := Section(graph, platform.Platform, localBinary)
			if err != nil {
				return nil, err
			}
			if err := source.Stage(pkg, []byte(Manifest([]Part{{OS: platform.OS, Section: local}}))); err != nil {
				return nil, err
			}
			if err := notices.Install(env.Workspace, pkg, notices.SDK); err != nil {
				return nil, err
			}
			assets := filepath.Join(directory, "assets")
			if err := os.Mkdir(assets, 0755); err != nil {
				return nil, err
			}
			asset := filepath.Join(assets, platform.Asset())
			if err := platform.placeBinary(binary, pkg, asset); err != nil {
				return nil, err
			}
			checksum, err := SHA256File(asset)
			if err != nil {
				return nil, err
			}
			checksums := map[string]string{platform.Asset(): checksum}
			if platform == Linux {
				tool, err := env.Fetch(ctx, slang.Linux, "archive")
				if err != nil {
					return nil, err
				}
				if err := extractBundleZip(tool, pkg, slang.Bundle); err != nil {
					return nil, err
				}
				if err := CopyFile(tool, filepath.Join(assets, Slang.Asset())); err != nil {
					return nil, err
				}
				if checksums[Slang.Asset()], err = SHA256File(tool); err != nil {
					return nil, err
				}
			}
			tag := platform.AssetTag(checksums)
			remoteBinary := platform.RemoteBinary(tag, checksum)
			if platform == Linux {
				remoteBinary += ", " + Slang.RemoteBinary(tag, checksums[Slang.Asset()])
			}
			remote, err := Section(graph, platform.Platform, remoteBinary)
			if err != nil {
				return nil, err
			}
			section := filepath.Join(directory, "section")
			if err := os.WriteFile(section, []byte(remote), 0644); err != nil {
				return nil, err
			}
			return PackageOutputs(pkg, assets, section)
		},
	}
}

func (platform Platform) sources(ctx context.Context, env *task.Env, graph framework.Graph) (SourcePackage, error) {
	products := Products(graph, platform.Platform)
	if err := notices.CheckSDK(env.Workspace, graph, platform.Platform, products); err != nil {
		return SourcePackage{}, err
	}
	return ResolveSourcePackage(ctx, env.Workspace, graph, platform.Platform, products, []string{PackageFiles})
}

// placeBinary puts the binary in the package and writes its download: the
// zip SwiftPM fetches, holding the bundle at its root.
func (platform Platform) placeBinary(binary, pkg, asset string) error {
	if platform.binarySlot() == "zip" {
		if err := extractBundleZip(binary, pkg, platform.Bundle); err != nil {
			return err
		}
		return CopyFile(binary, asset)
	}
	if err := archive.Extract(binary, filepath.Join(pkg, ".binary")); err != nil {
		return fmt.Errorf("unpack %s: %w", platform.Bundle, err)
	}
	if err := os.Rename(filepath.Join(pkg, ".binary", platform.Bundle), filepath.Join(pkg, platform.Bundle)); err != nil {
		return err
	}
	if err := os.Remove(filepath.Join(pkg, ".binary")); err != nil {
		return err
	}
	return archive.WriteZip(filepath.Join(pkg, platform.Bundle), asset)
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
