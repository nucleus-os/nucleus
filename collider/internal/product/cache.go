package product

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"syscall"
	"time"

	"github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2/content"
)

// MaterializeCached stages a verified OCI layer from the account cache. The
// caller supplies the descriptor from verified product metadata.
func MaterializeCached(ctx context.Context, source content.Fetcher, descriptor oci.Descriptor, destination string) error {
	account, err := CacheRoot()
	if err != nil {
		return err
	}
	root := filepath.Join(account, "products")
	if err := materializeCached(ctx, source, descriptor, destination, root); err != nil {
		return err
	}
	return prunePayloads(root, payloadCacheBudget)
}

// CacheRoot is the account cache shared by every checkout of this user.
func CacheRoot() (string, error) {
	account, err := os.UserCacheDir()
	if err != nil {
		return "", err
	}
	if runtime.GOOS == "darwin" {
		return filepath.Join(account, "Nucleus", "Collider"), nil
	}
	return filepath.Join(account, "nucleus", "collider"), nil
}

func materializeCached(ctx context.Context, source content.Fetcher, descriptor oci.Descriptor, destination, root string) error {
	if err := descriptor.Digest.Validate(); err != nil {
		return err
	}
	if descriptor.Digest.Algorithm() != digest.SHA256 {
		return fmt.Errorf("unsupported product layer digest %s", descriptor.Digest)
	}
	if err := os.MkdirAll(root, 0700); err != nil {
		return err
	}
	blob := filepath.Join(root, descriptor.Digest.Encoded())
	lease, err := os.OpenFile(blob+".lock", os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return err
	}
	defer lease.Close()
	if err := lockBlob(ctx, lease); err != nil {
		return err
	}
	if err := verifyCachedBlob(blob, descriptor); err != nil {
		if err := Materialize(ctx, source, descriptor, blob); err != nil {
			return err
		}
	}
	if err := Materialize(ctx, cachedBlob(blob), descriptor, destination); err != nil {
		return err
	}
	now := time.Now()
	return os.Chtimes(blob, now, now)
}

func lockBlob(ctx context.Context, lease *os.File) error {
	ticker := time.NewTicker(50 * time.Millisecond)
	defer ticker.Stop()
	for {
		if err := ctx.Err(); err != nil {
			return err
		}
		err := syscall.Flock(int(lease.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if !errors.Is(err, syscall.EWOULDBLOCK) {
			return err
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-ticker.C:
		}
	}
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
