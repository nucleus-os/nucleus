package swiftmanifest

import (
	"context"
	"fmt"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
)

// Key identifies the declared inputs to dumping one package manifest. The
// caller supplies the owning role's pinned toolchain, even on another host.
func Key(ctx context.Context, root, packagePath, role, toolchain string) (string, []byte, error) {
	if !filepath.IsLocal(packagePath) {
		return "", nil, fmt.Errorf("package path must be checkout-relative: %q", packagePath)
	}
	if role != "linux-x86_64" && role != "macos-arm64" {
		return "", nil, fmt.Errorf("unsupported Swift manifest role %q", role)
	}
	if strings.TrimSpace(toolchain) == "" {
		return "", nil, fmt.Errorf("a declared Swift toolchain identity is required")
	}

	packagePath = filepath.ToSlash(filepath.Clean(packagePath))
	manifest := filepath.ToSlash(filepath.Join(packagePath, "Package.swift"))
	sources, err := identity.GitSources(ctx, root, []string{
		manifest,
		"collider/internal/swiftmanifest/manifest.go",
		"collider/internal/swiftmanifest/key.go",
	})
	if err != nil {
		return "", nil, err
	}
	foundManifest := false
	for _, source := range sources {
		foundManifest = foundManifest || source.Path == manifest
	}
	if !foundManifest {
		return "", nil, fmt.Errorf("no Git-owned Swift manifest at %s", manifest)
	}
	inputs := identity.Inputs{
		Task:      "swift-manifest",
		Role:      role,
		Arguments: []string{packagePath, "package", "dump-package"},
		Outputs:   []string{"manifest"},
		Sources:   sources,
		Tools:     map[string]string{"swift": toolchain},
	}
	return inputs.Key()
}
