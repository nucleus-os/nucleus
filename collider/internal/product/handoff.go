package product

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"

	"github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
)

// A handoff carries the results one job of a contributor run produced to
// the dependent jobs of the same run and revision, which may not read them
// from the product store: they were never published. It is a directory of
// results, each a key's task and output descriptors, and the payloads they
// name, which an importer verifies against those descriptors. Its trust is
// the run's, so a handoff never reaches the account cache or the store.
type Handoff struct {
	directory string
	results   map[string]HandedResult
}

// HandedResult is one exported task result.
type HandedResult struct {
	Task    string                    `json:"task"`
	Outputs map[string]oci.Descriptor `json:"outputs"`
}

// Export adds key's outputs, by slot, to the handoff at directory.
func Export(directory, key, task string, outputs map[string]string) error {
	if err := validKey(key); err != nil {
		return err
	}
	blobs := filepath.Join(directory, "blobs")
	results := filepath.Join(directory, "results")
	for _, path := range []string{blobs, results} {
		if err := os.MkdirAll(path, 0755); err != nil {
			return err
		}
	}
	handed := HandedResult{Task: task, Outputs: make(map[string]oci.Descriptor, len(outputs))}
	for slot, path := range outputs {
		descriptor, err := copyBlob(path, blobs)
		if err != nil {
			return fmt.Errorf("export %s %s: %w", task, slot, err)
		}
		handed.Outputs[slot] = descriptor
	}
	data, err := json.MarshalIndent(handed, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(results, key+".json"), data, 0644)
}

func copyBlob(path, blobs string) (oci.Descriptor, error) {
	input, err := os.Open(path)
	if err != nil {
		return oci.Descriptor{}, err
	}
	defer input.Close()
	staging, err := os.CreateTemp(blobs, ".blob-*")
	if err != nil {
		return oci.Descriptor{}, err
	}
	defer os.Remove(staging.Name())
	digester := digest.Canonical.Digester()
	size, copyErr := io.Copy(io.MultiWriter(staging, digester.Hash()), input)
	if err := errors.Join(copyErr, staging.Close()); err != nil {
		return oci.Descriptor{}, err
	}
	descriptor := oci.Descriptor{MediaType: "application/octet-stream", Digest: digester.Digest(), Size: size}
	return descriptor, os.Rename(staging.Name(), filepath.Join(blobs, descriptor.Digest.Encoded()))
}

// OpenHandoff reads the handoff at directory.
func OpenHandoff(directory string) (*Handoff, error) {
	handoff := &Handoff{directory: directory, results: map[string]HandedResult{}}
	entries, err := os.ReadDir(filepath.Join(directory, "results"))
	if errors.Is(err, fs.ErrNotExist) {
		return handoff, nil
	}
	if err != nil {
		return nil, err
	}
	for _, entry := range entries {
		key, ok := strings.CutSuffix(entry.Name(), ".json")
		if !ok || validKey(key) != nil {
			return nil, fmt.Errorf("handoff entry %s is not a result", entry.Name())
		}
		data, err := os.ReadFile(filepath.Join(directory, "results", entry.Name()))
		if err != nil {
			return nil, err
		}
		var handed HandedResult
		if err := json.Unmarshal(data, &handed); err != nil {
			return nil, fmt.Errorf("handoff result %s: %w", key, err)
		}
		for slot, descriptor := range handed.Outputs {
			if err := descriptor.Digest.Validate(); err != nil || descriptor.Digest.Algorithm() != digest.SHA256 {
				return nil, fmt.Errorf("handoff result %s output %s has no SHA-256 digest", key, slot)
			}
		}
		handoff.results[key] = handed
	}
	return handoff, nil
}

// Result returns key's handed result.
func (h *Handoff) Result(key string) (HandedResult, bool) {
	result, ok := h.results[key]
	return result, ok
}

// Materialize stages a handed payload at destination, verified against its
// descriptor.
func (h *Handoff) Materialize(ctx context.Context, descriptor oci.Descriptor, destination string) error {
	return Materialize(ctx, cachedBlob(filepath.Join(h.directory, "blobs", descriptor.Digest.Encoded())), descriptor, destination)
}

func validKey(key string) error {
	if len(key) != 64 || strings.Trim(key, "0123456789abcdef") != "" {
		return fmt.Errorf("invalid task key %q", key)
	}
	return nil
}
