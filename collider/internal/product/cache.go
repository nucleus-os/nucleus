package product

import (
	"context"
	"fmt"
	"io"
	"os"
	"path/filepath"

	"github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2/content"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
)

// MaterializeCached stages a verified OCI layer from the account cache. The
// caller supplies the descriptor from verified product metadata.
func MaterializeCached(ctx context.Context, source content.Fetcher, descriptor oci.Descriptor, destination string) error {
	root, err := cache.Root()
	if err != nil {
		return err
	}
	return materializeCached(ctx, source, descriptor, destination, filepath.Join(root, "products"))
}

// materializeCached stages descriptor's payload at destination through the
// payload store at root, fetching it from source on a miss or when the
// cached copy fails verification.
func materializeCached(ctx context.Context, source content.Fetcher, descriptor oci.Descriptor, destination, root string) error {
	lease, err := leaseCached(ctx, source, descriptor, root)
	if err != nil {
		return err
	}
	defer lease.Release()
	return Materialize(ctx, cachedBlob(lease.Path), descriptor, destination)
}

// leaseCached leases descriptor's payload in the payload store at root,
// which copies it from source on a miss or when the cached copy fails
// verification.
func leaseCached(ctx context.Context, source content.Fetcher, descriptor oci.Descriptor, root string) (cache.Lease, error) {
	if err := descriptor.Digest.Validate(); err != nil {
		return cache.Lease{}, err
	}
	if descriptor.Digest.Algorithm() != digest.SHA256 {
		return cache.Lease{}, fmt.Errorf("unsupported product layer digest %s", descriptor.Digest)
	}
	return cache.At(root).Use(ctx, descriptor.Digest.Encoded(),
		func(blob string) bool { return verifyCachedBlob(blob, descriptor) == nil },
		func(staging string) error {
			return whileTransient(ctx, func() error { return Materialize(ctx, source, descriptor, staging) })
		})
}

func verifyCachedBlob(path string, descriptor oci.Descriptor) error {
	file, err := os.Open(path)
	if err != nil {
		return err
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil {
		return err
	}
	if !info.Mode().IsRegular() || info.Size() != descriptor.Size {
		return fmt.Errorf("invalid cached product size")
	}
	actual, err := digest.FromReader(file)
	if err != nil {
		return err
	}
	if actual != descriptor.Digest {
		return fmt.Errorf("invalid cached product digest")
	}
	return nil
}

type cachedBlob string

func (path cachedBlob) Fetch(_ context.Context, _ oci.Descriptor) (io.ReadCloser, error) {
	return os.Open(string(path))
}
