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
	"runtime"
	"syscall"
)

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

// Download acquires a file pinned by SHA-256 through the account cache and
// stages a verified copy at destination.
func Download(ctx context.Context, url, sum, destination string) error {
	if decoded, err := hex.DecodeString(sum); err != nil || len(decoded) != sha256.Size {
		return fmt.Errorf("invalid pinned SHA-256 %q", sum)
	}
	account, err := CacheRoot()
	if err != nil {
		return err
	}
	root := filepath.Join(account, "downloads")
	if err := os.MkdirAll(root, 0700); err != nil {
		return err
	}
	blob := filepath.Join(root, sum)
	unlock, err := lock(blob + ".lock")
	if err != nil {
		return err
	}
	defer unlock()
	if copyVerified(blob, sum, destination) == nil {
		return nil
	}
	if err := fetch(ctx, url, sum, blob); err != nil {
		return err
	}
	return copyVerified(blob, sum, destination)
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

// lock holds an exclusive kernel lock on path until the returned function runs.
func lock(path string) (func(), error) {
	file, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return nil, err
	}
	if err := syscall.Flock(int(file.Fd()), syscall.LOCK_EX); err != nil {
		file.Close()
		return nil, err
	}
	return func() { file.Close() }, nil
}
