package swiftmanifest

import (
	"context"
	"fmt"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
)

// Inputs identifies dumping one package manifest. Tools carries the owning
// role's declarations, even on another host.
func Inputs(ctx context.Context, root, packagePath, role string, tools map[string]string) (identity.Inputs, error) {
	if !filepath.IsLocal(packagePath) {
		return identity.Inputs{}, fmt.Errorf("package path must be checkout-relative: %q", packagePath)
	}
	if role != "linux-x86_64" && role != "macos-arm64" {
		return identity.Inputs{}, fmt.Errorf("unsupported Swift manifest role %q", role)
	}
	if strings.TrimSpace(tools["swift"]) == "" {
		return identity.Inputs{}, fmt.Errorf("a declared Swift toolchain identity is required")
	}

	packagePath = filepath.ToSlash(filepath.Clean(packagePath))
	manifest := filepath.ToSlash(filepath.Join(packagePath, "Package.swift"))
	sources, err := identity.GitSources(ctx, root, []string{
		manifest,
		"collider/internal/swiftmanifest/manifest.go",
		"collider/internal/swiftmanifest/key.go",
	})
	if err != nil {
		return identity.Inputs{}, err
	}
	foundManifest := false
	for _, source := range sources {
		foundManifest = foundManifest || source.Path == manifest
	}
	if !foundManifest {
		return identity.Inputs{}, fmt.Errorf("no Git-owned Swift manifest at %s", manifest)
	}
	return identity.Inputs{
		Task:      "swift-manifest",
		Role:      role,
		Arguments: []string{packagePath, "package", "dump-package"},
		Outputs:   []string{"manifest"},
		Sources:   sources,
		Tools:     tools,
	}, nil
}
