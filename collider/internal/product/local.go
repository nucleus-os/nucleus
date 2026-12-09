package product

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"

	"github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"

	"github.com/nucleus-os/nucleus/collider/internal/cache"
)

// A local result is a task's outputs this account executed and did not
// publish. Its payloads share the account's payload cache, under the same
// leases and budget as fetched products, and its index maps the task key to
// their descriptors. A local result never reaches the product store.
type LocalResult map[string]oci.Descriptor

// localRoots are the account cache's payload and local result directories.
func localRoots() (payloads, results string, err error) {
	account, err := cache.Root()
	if err != nil {
		return "", "", err
	}
	return filepath.Join(account, "products"), filepath.Join(account, "results"), nil
}

// SaveLocal admits outputs, by slot, to the payload cache and records them
// as key's local result.
func SaveLocal(ctx context.Context, key string, outputs map[string]string) (LocalResult, error) {
	payloads, results, err := localRoots()
	if err != nil {
		return nil, err
	}
	return saveLocal(ctx, payloads, results, key, outputs)
}

// LoadLocal returns key's local result when every payload it names is still
// cached.
func LoadLocal(ctx context.Context, key string) (LocalResult, bool, error) {
	payloads, results, err := localRoots()
	if err != nil {
		return nil, false, err
	}
	return loadLocal(ctx, payloads, results, key)
}

// MaterializeLocal stages a local result's payload from the payload cache.
func MaterializeLocal(ctx context.Context, descriptor oci.Descriptor, destination string) error {
	payloads, _, err := localRoots()
	if err != nil {
		return err
	}
	return materializeCached(ctx, evicted{}, descriptor, destination, payloads)
}

func saveLocal(ctx context.Context, payloads, results, key string, outputs map[string]string) (LocalResult, error) {
	result := make(LocalResult, len(outputs))
	for slot, path := range outputs {
		file, err := os.Open(path)
		if err != nil {
			return nil, err
		}
		info, err := file.Stat()
		if err == nil {
			var sum digest.Digest
			if sum, err = digest.FromReader(file); err == nil {
				result[slot] = oci.Descriptor{MediaType: "application/octet-stream", Digest: sum, Size: info.Size()}
			}
		}
		file.Close()
		if err != nil {
			return nil, err
		}
		if err := admit(ctx, payloads, path, result[slot]); err != nil {
			return nil, fmt.Errorf("admit %s: %w", slot, err)
		}
	}
	data, err := json.Marshal(result)
	if err != nil {
		return nil, err
	}
	if err := os.MkdirAll(results, 0700); err != nil {
		return nil, err
	}
	staging, err := os.CreateTemp(results, ".result-*")
	if err != nil {
		return nil, err
	}
	defer os.Remove(staging.Name())
	_, err = staging.Write(data)
	if err := errors.Join(err, staging.Close()); err != nil {
		return nil, err
	}
	return result, os.Rename(staging.Name(), filepath.Join(results, key+".json"))
}

// admit stores path's payload in the payload cache through a staged copy,
// which keeps the caller's file. Each admission stages in its own directory,
// because concurrent tasks may admit the same payload, and beside the
// caller's file, so a killed admission leaves its copy in the task's scratch
// rather than the shared cache.
func admit(ctx context.Context, payloads, path string, descriptor oci.Descriptor) error {
	if err := os.MkdirAll(payloads, 0700); err != nil {
		return err
	}
	stage, err := os.MkdirTemp(filepath.Dir(path), ".admit-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(stage)
	return materializeCached(ctx, cachedBlob(path), descriptor, filepath.Join(stage, "payload"), payloads)
}

func loadLocal(ctx context.Context, payloads, results, key string) (LocalResult, bool, error) {
	data, err := os.ReadFile(filepath.Join(results, key+".json"))
	if errors.Is(err, os.ErrNotExist) {
		return nil, false, nil
	}
	if err != nil {
		return nil, false, err
	}
	var result LocalResult
	if err := json.Unmarshal(data, &result); err != nil {
		return nil, false, fmt.Errorf("local result %s: %w", key, err)
	}
	for _, descriptor := range result {
		if err := descriptor.Digest.Validate(); err != nil {
			return nil, false, fmt.Errorf("local result %s: %w", key, err)
		}
		// A reclaimed payload makes the result a miss.
		if _, err := os.Stat(filepath.Join(payloads, descriptor.Digest.Encoded())); err != nil {
			return nil, false, nil
		}
	}
	return result, true, ctx.Err()
}

// evicted is the source of a payload that is only ever local: once the
// cache reclaims it, nothing can fetch it again.
type evicted struct{}

func (evicted) Fetch(context.Context, oci.Descriptor) (_ io.ReadCloser, err error) {
	return nil, errors.New("the local result's payload was reclaimed")
}
