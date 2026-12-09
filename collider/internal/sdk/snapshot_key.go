package sdk

import (
	"context"
	"fmt"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/opencontainers/go-digest"
)

// SnapshotKey binds export to the rendered source manifest, effective sources,
// and the two binary artifacts it installs in the snapshot.
func SnapshotKey(ctx context.Context, workspace, macOSManifest, linuxManifest, framework, skia, gitToolchain string) (string, []byte, error) {
	for _, value := range []string{framework, skia} {
		sum := digest.Digest(value)
		if err := sum.Validate(); err != nil || sum.Algorithm() != digest.SHA256 {
			return "", nil, fmt.Errorf("invalid SDK binary SHA-256 digest %q", value)
		}
	}
	if strings.TrimSpace(gitToolchain) == "" {
		return "", nil, fmt.Errorf("declare the SDK snapshot Git toolchain")
	}
	paths, manifest, err := sourcePackageInputs(workspace, macOSManifest, linuxManifest)
	if err != nil {
		return "", nil, err
	}
	selected := []string{
		"sdk-package",
		"collider/internal/sdk/manifest.go",
		"collider/internal/sdk/snapshot.go",
		"collider/internal/sdk/snapshot_key.go",
		"collider/internal/sdk/source_package.go",
		"collider/internal/swiftmanifest/closure.go",
	}
	for _, path := range paths {
		selected = append(selected, path)
	}
	const tracy = "swift-tracy/third-party/tracy"
	var tracySources []identity.Source
	if _, ok := paths["TracyBridge"]; ok {
		selected = append(selected, tracy)
		tracySources, err = identity.GitSources(ctx, filepath.Join(workspace, tracy), []string{"public"})
		if err != nil {
			return "", nil, fmt.Errorf("read Tracy SDK header inputs: %w", err)
		}
		for i := range tracySources {
			tracySources[i].Path = filepath.ToSlash(filepath.Join(tracy, tracySources[i].Path))
		}
	}
	sources, err := identity.GitSources(ctx, workspace, selected)
	if err != nil {
		return "", nil, err
	}
	inputs := identity.Inputs{
		Task:    "sdk.export",
		Role:    "macos-arm64",
		Outputs: []string{"snapshot"},
		Sources: append(sources, tracySources...),
		Tools:   map[string]string{"git": gitToolchain},
		Consumed: map[string]string{
			"manifest":          digest.FromBytes(manifest).String(),
			"macos-xcframework": framework,
			"linux-skia-zip":    skia,
		},
	}
	return inputs.Key()
}
