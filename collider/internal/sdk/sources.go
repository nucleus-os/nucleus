package sdk

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/swiftmanifest"
)

const tracyCheckout = "swift-tracy/third-party/tracy"

// SourcePackage is the SDK source closure of both roles. Its key inputs and
// its staged files come from the same Git sources.
type SourcePackage struct {
	workspace string
	Manifest  []byte
	// Sources are the effective inputs, including the recipe files that shape
	// the package. Staged maps each copied source to its package paths; nested
	// target directories copy a file into each target.
	Sources []identity.Source
	Staged  map[string][]string
}

// ResolveSourcePackage selects the SDK sources from both roles' Swift
// declarations and renders the package manifest.
func ResolveSourcePackage(ctx context.Context, workspace string, macOSManifest, linuxManifest []byte) (SourcePackage, error) {
	pins, err := os.ReadFile(filepath.Join(workspace, "Package.resolved"))
	if err != nil {
		return SourcePackage{}, err
	}
	targets := make(map[string]string)
	for _, role := range []struct {
		platform string
		manifest []byte
	}{{"macos", macOSManifest}, {"linux", linuxManifest}} {
		closure, err := swiftmanifest.ResolveClosure(bytes.NewReader(role.manifest), role.platform, sdkProducts)
		if err != nil {
			return SourcePackage{}, err
		}
		for name, declaration := range closure.Targets {
			var target struct {
				Path string `json:"path"`
			}
			if err := json.Unmarshal(declaration, &target); err != nil {
				return SourcePackage{}, err
			}
			if !filepath.IsLocal(target.Path) || target.Path == "." || !filepath.IsLocal(name) || filepath.Base(name) != name || name == "." {
				return SourcePackage{}, fmt.Errorf("invalid SDK target path: %s at %q", name, target.Path)
			}
			if existing, ok := targets[name]; ok && existing != target.Path {
				return SourcePackage{}, fmt.Errorf("SDK target %s has conflicting source paths", name)
			}
			targets[name] = filepath.ToSlash(filepath.Clean(target.Path))
		}
	}
	var manifest bytes.Buffer
	if err := RenderManifest(bytes.NewReader(macOSManifest), bytes.NewReader(linuxManifest), bytes.NewReader(pins), &manifest); err != nil {
		return SourcePackage{}, err
	}

	recipe := []string{
		"collider/internal/archive/tree.go",
		"collider/internal/sdk/manifest.go",
		"collider/internal/sdk/snapshot.go",
		"collider/internal/sdk/sources.go",
		"collider/internal/swiftmanifest/closure.go",
	}
	selected := append([]string{"sdk-package"}, recipe...)
	for _, name := range slices.Sorted(maps.Keys(targets)) {
		selected = append(selected, targets[name])
	}
	sources, err := identity.GitSources(ctx, workspace, selected)
	if err != nil {
		return SourcePackage{}, err
	}
	staged := make(map[string][]string)
	for _, source := range sources {
		if source.Mode == "160000" {
			return SourcePackage{}, fmt.Errorf("SDK source %s is a submodule", source.Path)
		}
		if slices.Contains(recipe, source.Path) {
			continue
		}
		if relative, ok := strings.CutPrefix(source.Path, "sdk-package/"); ok {
			staged[source.Path] = []string{relative}
			continue
		}
		for _, name := range slices.Sorted(maps.Keys(targets)) {
			if relative, ok := strings.CutPrefix(source.Path, targets[name]+"/"); ok {
				staged[source.Path] = append(staged[source.Path], "Sources/"+name+"/"+relative)
			}
		}
	}
	if _, ok := targets["TracyBridge"]; ok {
		tracy, err := identity.GitSources(ctx, filepath.Join(workspace, tracyCheckout), []string{"public"})
		if err != nil {
			return SourcePackage{}, fmt.Errorf("read Tracy SDK header inputs: %w", err)
		}
		for _, source := range tracy {
			relative := strings.TrimPrefix(source.Path, "public/")
			source.Path = tracyCheckout + "/" + source.Path
			staged[source.Path] = []string{"Sources/TracyBridge/tracy-public/" + relative}
			sources = append(sources, source)
		}
	}
	if _, ok := staged["sdk-package/Package.swift"]; ok {
		return SourcePackage{}, fmt.Errorf("sdk-package must not carry Package.swift; the SDK manifest is generated")
	}
	return SourcePackage{workspace: workspace, Manifest: manifest.Bytes(), Sources: sources, Staged: staged}, nil
}

// Stage copies exactly the keyed sources and the rendered manifest.
func (source SourcePackage) Stage(output string) error {
	stage, err := os.MkdirTemp(filepath.Dir(output), ".sdk-sources-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(stage)
	for _, input := range source.Sources {
		for _, destination := range source.Staged[input.Path] {
			if err := copySource(filepath.Join(source.workspace, input.Path), filepath.Join(stage, destination), input.Mode); err != nil {
				return fmt.Errorf("stage SDK source %s: %w", input.Path, err)
			}
		}
	}
	if err := os.WriteFile(filepath.Join(stage, "Package.swift"), source.Manifest, 0644); err != nil {
		return err
	}
	return os.Rename(stage, output)
}

func copySource(from, to, mode string) error {
	if err := os.MkdirAll(filepath.Dir(to), 0755); err != nil {
		return err
	}
	switch mode {
	case "120000":
		target, err := os.Readlink(from)
		if err != nil {
			return err
		}
		return os.Symlink(target, to)
	case "100644", "100755":
	default:
		return fmt.Errorf("unsupported source mode %s", mode)
	}
	input, err := os.Open(from)
	if err != nil {
		return err
	}
	defer input.Close()
	permissions := os.FileMode(0644)
	if mode == "100755" {
		permissions = 0755
	}
	output, err := os.OpenFile(to, os.O_CREATE|os.O_EXCL|os.O_WRONLY, permissions)
	if err != nil {
		return err
	}
	_, err = io.Copy(output, input)
	return errors.Join(err, output.Close())
}
