package sdk

import (
	"context"
	"fmt"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/opencontainers/go-digest"
)

// LinuxSkiaKey names the bundle by its real source inputs and the digest of the
// prebuilt it consumes. Tools carries the linux-x86_64 role's declarations, so
// a foreign consumer derives the same key.
func LinuxSkiaKey(ctx context.Context, workspace, prebuilt string, tools map[string]string) (identity.Inputs, error) {
	sum := digest.Digest(prebuilt)
	if err := sum.Validate(); err != nil || sum.Algorithm() != digest.SHA256 {
		return identity.Inputs{}, fmt.Errorf("the Skia prebuilt must have a SHA-256 digest")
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
		return identity.Inputs{}, err
	}
	return identity.Inputs{
		Task:      "sdk.skia-bundle.linux",
		Role:      "linux-x86_64",
		Arguments: []string{linuxSkiaTriple},
		Outputs:   []string{"zip"},
		Sources:   sources,
		Tools:     tools,
		Consumed:  map[string]string{"prebuilt": prebuilt},
	}, nil
}
