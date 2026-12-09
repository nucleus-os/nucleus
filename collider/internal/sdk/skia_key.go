package sdk

import (
	"context"
	"fmt"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/opencontainers/go-digest"
)

// LinuxSkiaKey names the bundle by its real source inputs and the digest of the
// prebuilt it consumes. A foreign consumer uses the same declared tool facts.
func LinuxSkiaKey(ctx context.Context, workspace, prebuilt, swift, clang, ar, goToolchain string) (string, []byte, error) {
	sum := digest.Digest(prebuilt)
	if err := sum.Validate(); err != nil || sum.Algorithm() != digest.SHA256 {
		return "", nil, fmt.Errorf("the Skia prebuilt must have a SHA-256 digest")
	}
	for _, tool := range []string{swift, clang, ar, goToolchain} {
		if strings.TrimSpace(tool) == "" {
			return "", nil, fmt.Errorf("declare the Swift, Clang, archive, and Go toolchain identities")
		}
	}
	paths := []string{
		"collider/internal/sdk/linux_skia.go",
		"collider/internal/sdk/skia_archive.go",
		"collider/internal/sdk/skia_headers.go",
		"collider/internal/sdk/skia_key.go",
		"collider/internal/sdk/skia_producer.go",
		"collider/cmd/collider/sdk.go",
	}
	for _, bridge := range skiaSDKBridges {
		paths = append(paths, bridge, filepath.Join(filepath.Dir(bridge), "include"))
	}
	sources, err := identity.GitSources(ctx, workspace, paths)
	if err != nil {
		return "", nil, err
	}
	inputs := identity.Inputs{
		Task:      "sdk.skia-bundle.linux",
		Role:      "linux-x86_64",
		Arguments: []string{linuxSkiaTriple},
		Outputs:   []string{"zip"},
		Sources:   sources,
		Tools:     map[string]string{"swift": swift, "clang++": clang, "llvm-ar": ar, "go": goToolchain},
		Consumed:  map[string]string{"prebuilt": prebuilt},
	}
	return inputs.Key()
}
