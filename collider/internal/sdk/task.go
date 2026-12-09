package sdk

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdklayout"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/sdk"

// Repository is the GitHub repository the SDK publishes to; its releases
// hold each platform's binary.
const Repository = "nucleus-os/nucleus-sdk"

// A Platform is one slice of the SDK: what one role's SwiftPM evaluates, and
// the native binary that role builds.
type Platform struct {
	// Name is the platform as SwiftPM declarations name it; OS as os() does.
	Name, OS string
	// Declarations produces the role's package declarations; Binary its
	// native Skia binary, a tar or a zip of Bundle.
	Declarations, Binary string
	// Target is the binary target's name, and Bundle its directory.
	Target, Bundle string
}

// Platforms are the SDK's slices.
var (
	MacOS = Platform{
		Name: "macos", OS: "macOS", Declarations: "swift-manifest." + role.MacOS, Binary: "sdk.skia-framework.macos",
		Target: "NucleusSkia", Bundle: sdklayout.SkiaXCFramework,
	}
	Linux = Platform{
		Name: "linux", OS: "Linux", Declarations: "swift-manifest." + role.Linux, Binary: "sdk.skia-bundle.linux",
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

// AssetTag names the GitHub release that holds a binary with this checksum,
// so an unchanged binary keeps its download.
func (platform Platform) AssetTag(checksum string) string {
	digest := sha256.Sum256([]byte(checksum))
	return "nucleus-skia-" + platform.Name + "-" + hex.EncodeToString(digest[:])[:16]
}

// AssetURL is where SwiftPM downloads the binary with this checksum.
func (platform Platform) AssetURL(checksum string) string {
	return "https://github.com/" + Repository + "/releases/download/" + platform.AssetTag(checksum) + "/" + platform.Asset()
}

// RemoteBinary declares the binary as the release downloads it.
func (platform Platform) RemoteBinary(checksum string) string {
	return ".binaryTarget(name: " + strconv.Quote(platform.Target) + ", url: " + strconv.Quote(platform.AssetURL(checksum)) +
		", checksum: " + strconv.Quote(checksum) + ")"
}

func (platform Platform) localBinary() string {
	return ".binaryTarget(name: " + strconv.Quote(platform.Target) + ", path: " + strconv.Quote(platform.Bundle) + ")"
}

// Slice assembles the platform's SDK package from its role's declarations,
// the sources they reach, and its binary. It reads no tools, so any host
// derives the same bytes. Its outputs are the package with the binary in
// place, as a consumer of an unpublished build resolves it; the binary's
// download; and the platform's manifest section as the release declares it.
func Slice(name string, platform Platform) task.Task {
	return task.Task{
		Name:    name,
		Needs:   []string{platform.Declarations, platform.Binary},
		Recipe:  recipe,
		Outputs: []string{"package", "asset", "section"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			source, _, err := platform.sources(ctx, env)
			if err != nil {
				return identity.Inputs{}, err
			}
			consumed := make(map[string]string)
			if consumed["declarations"], err = env.Digest(platform.Declarations, "manifest"); err != nil {
				return identity.Inputs{}, err
			}
			if consumed["binary"], err = env.Digest(platform.Binary, platform.binarySlot()); err != nil {
				return identity.Inputs{}, err
			}
			pins, err := identity.GitSources(ctx, env.Workspace, []string{"Package.resolved"})
			return identity.Inputs{Arguments: []string{platform.Name}, Sources: append(pins, source.Sources...), Consumed: consumed}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			source, declarations, err := platform.sources(ctx, env)
			if err != nil {
				return nil, err
			}
			pins, err := os.ReadFile(filepath.Join(env.Workspace, "Package.resolved"))
			if err != nil {
				return nil, err
			}
			binary, err := env.Fetch(ctx, platform.Binary, platform.binarySlot())
			if err != nil {
				return nil, err
			}
			pkg := filepath.Join(directory, "package")
			local, err := Section(bytes.NewReader(declarations), bytes.NewReader(pins), platform.Name, platform.localBinary())
			if err != nil {
				return nil, err
			}
			if err := source.Stage(pkg, []byte(Manifest([]Part{{OS: platform.OS, Section: local}}))); err != nil {
				return nil, err
			}
			asset := filepath.Join(directory, "asset")
			if err := platform.placeBinary(binary, pkg, asset); err != nil {
				return nil, err
			}
			checksum, err := sha256File(asset)
			if err != nil {
				return nil, err
			}
			remote, err := Section(bytes.NewReader(declarations), bytes.NewReader(pins), platform.Name, platform.RemoteBinary(checksum))
			if err != nil {
				return nil, err
			}
			section := filepath.Join(directory, "section")
			if err := os.WriteFile(section, []byte(remote), 0644); err != nil {
				return nil, err
			}
			tree := filepath.Join(directory, "package.tar")
			if err := archive.Write(pkg, tree); err != nil {
				return nil, err
			}
			return map[string]string{"package": tree, "asset": asset, "section": section}, nil
		},
	}
}

func (platform Platform) sources(ctx context.Context, env *task.Env) (SourcePackage, []byte, error) {
	path, err := env.Fetch(ctx, platform.Declarations, "manifest")
	if err != nil {
		return SourcePackage{}, nil, err
	}
	declarations, err := os.ReadFile(path)
	if err != nil {
		return SourcePackage{}, nil, err
	}
	source, err := ResolveSourcePackage(ctx, env.Workspace, platform.Name, declarations)
	return source, declarations, err
}

// placeBinary puts the binary in the package and writes its download: the
// zip SwiftPM fetches, holding the bundle at its root.
func (platform Platform) placeBinary(binary, pkg, asset string) error {
	if platform.binarySlot() == "zip" {
		if err := extractBundleZip(binary, pkg, platform.Bundle); err != nil {
			return err
		}
		return copyFile(binary, asset)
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

func copyFile(from, to string) error {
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

func sha256File(path string) (string, error) {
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
