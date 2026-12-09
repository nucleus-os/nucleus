package acquire

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/cache"
)

// Fetch leases a file pinned by SHA-256 in the account cache's downloads,
// fetching it on a miss. The caller reads it at the lease's path and
// releases the lease when done.
func Fetch(ctx context.Context, url, sum string) (cache.Lease, error) {
	if decoded, err := hex.DecodeString(sum); err != nil || len(decoded) != sha256.Size {
		return cache.Lease{}, fmt.Errorf("invalid pinned SHA-256 %q", sum)
	}
	store, err := cache.Open("downloads")
	if err != nil {
		return cache.Lease{}, err
	}
	return store.Use(ctx, sum,
		func(path string) bool { return verify(path, sum) == nil },
		func(staging string) error { return fetch(ctx, url, sum, staging) })
}

// Download stages a verified copy of a pinned file at destination.
func Download(ctx context.Context, url, sum, destination string) error {
	lease, err := Fetch(ctx, url, sum)
	if err != nil {
		return err
	}
	defer lease.Release()
	return copyVerified(lease.Path, sum, destination)
}

func verify(path, sum string) error {
	file, err := os.Open(path)
	if err != nil {
		return err
	}
	defer file.Close()
	hash := sha256.New()
	if _, err := io.Copy(hash, file); err != nil {
		return err
	}
	if hex.EncodeToString(hash.Sum(nil)) != sum {
		return fmt.Errorf("%s does not match sha256:%s", path, sum)
	}
	return nil
}

func fetch(ctx context.Context, url, sum, destination string) error {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return err
	}
	response, err := http.DefaultClient.Do(request)
	if err != nil {
		return err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return fmt.Errorf("download %s: %s", url, response.Status)
	}
	return writeVerified(response.Body, sum, destination)
}

func copyVerified(source, sum, destination string) error {
	input, err := os.Open(source)
	if err != nil {
		return err
	}
	defer input.Close()
	return writeVerified(input, sum, destination)
}

func writeVerified(input io.Reader, sum, destination string) error {
	staging, err := os.CreateTemp(filepath.Dir(destination), ".collider-download-*")
	if err != nil {
		return err
	}
	defer os.Remove(staging.Name())
	hash := sha256.New()
	_, copyErr := io.Copy(io.MultiWriter(staging, hash), input)
	if err := errors.Join(copyErr, staging.Close()); err != nil {
		return err
	}
	if hex.EncodeToString(hash.Sum(nil)) != sum {
		return fmt.Errorf("download does not match sha256:%s", sum)
	}
	return os.Rename(staging.Name(), destination)
}
