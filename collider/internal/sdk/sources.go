package sdk

import (
	"context"
	"errors"
	"fmt"
	"io"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
)

// PackageFiles is the directory whose files the published package carries
// at its root: the README, plugin metadata, skill, interface baselines and
// the workflow its repository runs for each version it tags.
// The facades and their tests beside it are modules, staged only as the
// product closure reaches them.
const PackageFiles = "sdk/package"

// included names the directory, inside a module's staged sources, that
// holds the submodule directory it includes from: tracy-public for Tracy's
// public directory.
func included(checkout framework.Checkout) string {
	return filepath.Base(checkout.Submodule) + "-" + strings.ReplaceAll(checkout.Directory, "/", "-")
}

// SourcePackage is the SDK source closure of one platform. Its key inputs
// and its staged files come from the same Git sources.
type SourcePackage struct {
	workspace string
	// Sources are the effective inputs. Staged maps each copied source to its
	// package paths; nested target directories copy a file into each target.
	Sources []identity.Source
	Staged  map[string][]string
}

// Paths are the repository paths whose changes reach the SDK's clients: the
// published package's own files and the sources of every module the
// products of a platform link.
func Paths(graph framework.Graph, platforms ...Platform) ([]string, error) {
	paths := map[string]bool{PackageFiles: true}
	for _, platform := range platforms {
		modules, _, err := closure(graph, platform.Platform, Products(graph, platform.Platform))
		if err != nil {
			return nil, err
		}
		for _, module := range modules {
			paths[filepath.ToSlash(filepath.Clean(module.Path))] = true
			if module.Checkout != (framework.Checkout{}) {
				paths[module.Checkout.Submodule] = true
			}
		}
	}
	return slices.Sorted(maps.Keys(paths)), nil
}

// ResolveSourcePackage selects the sources platform's SwiftPM reaches from
// roots, and the files of each extra directory at the package's root.
func ResolveSourcePackage(ctx context.Context, workspace string, graph framework.Graph, platform framework.Platform, roots, extra []string) (SourcePackage, error) {
	modules, _, err := closure(graph, platform, roots)
	if err != nil {
		return SourcePackage{}, err
	}
	targets := make(map[string]string)
	excluded := make(map[string][]string)
	for _, module := range modules {
		if !filepath.IsLocal(module.Path) || module.Path == "." {
			return SourcePackage{}, fmt.Errorf("invalid SDK target path: %s at %q", module.Name, module.Path)
		}
		if platform == framework.Android {
			excluded[module.Name] = values(module.Exclude, platform)
		}
		targets[module.Name] = filepath.ToSlash(filepath.Clean(module.Path))
	}
	selected := slices.Clone(extra)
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
		if root := slices.IndexFunc(extra, func(directory string) bool { return strings.HasPrefix(source.Path, directory+"/") }); root >= 0 {
			path := strings.TrimPrefix(source.Path, extra[root]+"/")
			// Only the Linux manifest declares the shader plugin, and only a
			// prebuilt package, which holds no module's sources, the target
			// that links its archive.
			if platform != framework.Linux && strings.HasPrefix(path, "Plugins/BitmeadowShaders/") || len(modules) > 0 && strings.HasPrefix(path, "Sources/BitmeadowLink/") {
				continue
			}
			staged[source.Path] = []string{path}
			continue
		}
		for _, name := range slices.Sorted(maps.Keys(targets)) {
			if relative, ok := strings.CutPrefix(source.Path, targets[name]+"/"); ok {
				if slices.ContainsFunc(excluded[name], func(path string) bool {
					return relative == path || strings.HasPrefix(relative, path+"/")
				}) {
					continue
				}
				staged[source.Path] = append(staged[source.Path], "Sources/"+name+"/"+relative)
			}
		}
	}
	// The destination package reads only staged inputs. Omitted sources
	// must not invalidate the host when another platform changes.
	sources = slices.DeleteFunc(sources, func(source identity.Source) bool { return len(staged[source.Path]) == 0 })
	for _, module := range modules {
		if module.Checkout == (framework.Checkout{}) {
			continue
		}
		upstream, err := framework.CheckoutSources(ctx, workspace, module.Checkout)
		if err != nil {
			return SourcePackage{}, fmt.Errorf("%s: %w", module.Name, err)
		}
		for _, source := range upstream {
			relative := strings.TrimPrefix(source.Path, module.Checkout.Path()+"/")
			staged[source.Path] = []string{"Sources/" + module.Name + "/" + included(module.Checkout) + "/" + relative}
			sources = append(sources, source)
		}
	}
	for _, directory := range extra {
		if _, ok := staged[directory+"/Package.swift"]; ok {
			return SourcePackage{}, fmt.Errorf("%s must not carry Package.swift; the manifest is generated", directory)
		}
	}
	return SourcePackage{workspace: workspace, Sources: sources, Staged: staged}, nil
}

// Stage copies exactly the keyed sources and the manifest.
func (source SourcePackage) Stage(output string, manifest []byte) error {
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
	if err := os.WriteFile(filepath.Join(stage, "Package.swift"), manifest, 0644); err != nil {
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
