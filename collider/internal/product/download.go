package product

import (
	"context"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"

	digest "github.com/opencontainers/go-digest"
)

// Download acquires a file pinned by SHA-256 through the account cache and
// stages a verified copy at destination.
func Download(ctx context.Context, url, sha256, destination string) error {
	if decoded, err := hex.DecodeString(sha256); err != nil || len(decoded) != 32 {
		return fmt.Errorf("invalid pinned SHA-256 %q", sha256)
	}
	expected := digest.NewDigestFromEncoded(digest.SHA256, sha256)
	account, err := CacheRoot()
	if err != nil {
		return err
	}
	root := filepath.Join(account, "downloads")
	if err := os.MkdirAll(root, 0700); err != nil {
		return err
	}
	blob := filepath.Join(root, sha256)
	lease, err := os.OpenFile(blob+".lock", os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return err
	}
	defer lease.Close()
	if err := lockBlob(ctx, lease); err != nil {
		return err
	}
	if fileDigest(blob) != expected {
		if err := fetchURL(ctx, url, expected, blob); err != nil {
			return err
		}
	}
	return copyVerified(blob, expected, destination)
}

func fetchURL(ctx context.Context, url string, expected digest.Digest, destination string) error {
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
	return writeVerified(response.Body, expected, destination)
}

func copyVerified(source string, expected digest.Digest, destination string) error {
	input, err := os.Open(source)
	if err != nil {
		return err
	}
	defer input.Close()
	return writeVerified(input, expected, destination)
}

func writeVerified(input io.Reader, expected digest.Digest, destination string) error {
	staging, err := os.CreateTemp(filepath.Dir(destination), ".collider-download-*")
	if err != nil {
		return err
	}
	defer os.Remove(staging.Name())
	verifier := expected.Verifier()
	_, copyErr := io.Copy(io.MultiWriter(staging, verifier), input)
	if err := errors.Join(copyErr, staging.Close()); err != nil {
		return err
	}
	if !verifier.Verified() {
		return fmt.Errorf("download does not match %s", expected)
	}
	return os.Rename(staging.Name(), destination)
}

func fileDigest(path string) digest.Digest {
	file, err := os.Open(path)
	if err != nil {
		return ""
	}
	defer file.Close()
	sum, err := digest.FromReader(file)
	if err != nil {
		return ""
	}
	return sum
}
