package sdk

import (
	"bytes"
	"encoding/json"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"

	"github.com/nucleus-os/nucleus/collider/internal/swiftmanifest"
)

// PrepareSourcePackage stages the union of the two SDK roles' source
// closures and renders the local package manifest.
func PrepareSourcePackage(workspace, macOSManifest, linuxManifest, output string) error {
	paths, manifest, err := sourcePackageInputs(workspace, macOSManifest, linuxManifest)
	if err != nil {
		return err
	}

	stage, err := os.MkdirTemp(filepath.Dir(output), ".sdk-sources-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(stage)
	if err := os.CopyFS(stage, os.DirFS(filepath.Join(workspace, "sdk-package"))); err != nil {
		return fmt.Errorf("copy SDK package metadata: %w", err)
	}
	sources := filepath.Join(stage, "Sources")
	for _, name := range slices.Sorted(maps.Keys(paths)) {
		if err := os.CopyFS(filepath.Join(sources, name), os.DirFS(filepath.Join(workspace, paths[name]))); err != nil {
			return fmt.Errorf("copy SDK target %s: %w", name, err)
		}
	}
	if _, ok := paths["TracyBridge"]; ok {
		headers := filepath.Join(workspace, "swift-tracy", "third-party", "tracy", "public")
		if err := os.CopyFS(filepath.Join(sources, "TracyBridge", "tracy-public"), os.DirFS(headers)); err != nil {
			return fmt.Errorf("copy Tracy headers: %w", err)
		}
	}
	if err := os.WriteFile(filepath.Join(stage, "Package.swift"), manifest, 0644); err != nil {
		return err
	}
	return os.Rename(stage, output)
}

func sourcePackageInputs(workspace, macOSManifest, linuxManifest string) (map[string]string, []byte, error) {
	macOS, err := os.ReadFile(macOSManifest)
	if err != nil {
		return nil, nil, err
	}
	linux, err := os.ReadFile(linuxManifest)
	if err != nil {
		return nil, nil, err
	}
	pins, err := os.ReadFile(filepath.Join(workspace, "Package.resolved"))
	if err != nil {
		return nil, nil, err
	}
	paths := make(map[string]string)
	for _, role := range []struct {
		platform string
		manifest []byte
	}{{"macos", macOS}, {"linux", linux}} {
		closure, err := swiftmanifest.ResolveClosure(bytes.NewReader(role.manifest), role.platform, sdkProducts)
		if err != nil {
			return nil, nil, err
		}
		for name, declaration := range closure.Targets {
			var target struct {
				Path string `json:"path"`
			}
			if err := json.Unmarshal(declaration, &target); err != nil {
				return nil, nil, err
			}
			if !filepath.IsLocal(target.Path) || target.Path == "." || !filepath.IsLocal(name) || filepath.Base(name) != name || name == "." {
				return nil, nil, fmt.Errorf("invalid SDK target path: %s at %q", name, target.Path)
			}
			if existing, ok := paths[name]; ok && existing != target.Path {
				return nil, nil, fmt.Errorf("SDK target %s has conflicting source paths", name)
			}
			paths[name] = target.Path
		}
	}
	var manifest bytes.Buffer
	if err := RenderManifest(bytes.NewReader(macOS), bytes.NewReader(linux), bytes.NewReader(pins), &manifest); err != nil {
		return nil, nil, err
	}

	return paths, manifest.Bytes(), nil
}
