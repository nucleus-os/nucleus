package product

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"

	"github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
)

// A handoff holds the results other jobs of a run that cannot publish
// produced, which this job may not read from the product store: they were
// never published. It is a directory of results, each a key's task and
// output descriptors, and the payloads they name, which an importer verifies
// against those descriptors. Each result arrives as one archive Pack writes.
// Its trust is the run's, so a handoff never reaches the account cache or
// the store.
type Handoff struct {
	directory string
	mu        sync.Mutex
	results   map[string]HandedResult
}

// NewHandoff opens an empty handoff at directory.
func NewHandoff(directory string) *Handoff {
	return &Handoff{directory: directory, results: map[string]HandedResult{}}
}

// Pack writes key's outputs, by slot, as one handoff archive at path.
func Pack(key, task string, outputs map[string]string, path string) error {
	staging, err := os.MkdirTemp(filepath.Dir(path), ".handoff-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(staging)
	if err := export(staging, key, task, outputs); err != nil {
		return err
	}
	return archive.Write(staging, path)
}

// Add unpacks the archive Pack wrote for key into the handoff.
func (h *Handoff) Add(key, path string) error {
	if err := validKey(key); err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Join(h.directory, "blobs"), 0755); err != nil {
		return err
	}
	staging, err := os.MkdirTemp(h.directory, ".add-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(staging)
	unpacked := filepath.Join(staging, "result")
	if err := archive.Extract(path, unpacked); err != nil {
		return fmt.Errorf("unpack the handed result %s: %w", key, err)
	}
	staging = unpacked
	entries, err := os.ReadDir(filepath.Join(staging, "results"))
	if err != nil || len(entries) != 1 || entries[0].Name() != key+".json" {
		return fmt.Errorf("the handed archive for %s does not hold exactly its result", key)
	}
	data, err := os.ReadFile(filepath.Join(staging, "results", key+".json"))
	if err != nil {
		return err
	}
	var handed HandedResult
	if err := json.Unmarshal(data, &handed); err != nil {
		return fmt.Errorf("handoff result %s: %w", key, err)
	}
	// Outputs with the same contents name one blob, which moves once.
	moved := map[string]bool{}
	for slot, descriptor := range handed.Outputs {
		if err := descriptor.Digest.Validate(); err != nil || descriptor.Digest.Algorithm() != digest.SHA256 {
			return fmt.Errorf("handoff result %s output %s has no SHA-256 digest", key, slot)
		}
		blob := descriptor.Digest.Encoded()
		if moved[blob] {
			continue
		}
		moved[blob] = true
		if err := os.Rename(filepath.Join(staging, "blobs", blob), filepath.Join(h.directory, "blobs", blob)); err != nil {
			return fmt.Errorf("handoff result %s output %s: %w", key, slot, err)
		}
	}
	h.mu.Lock()
	h.results[key] = handed
	h.mu.Unlock()
	return nil
}

// HandedResult is one exported task result.
type HandedResult struct {
	Task    string                    `json:"task"`
	Outputs map[string]oci.Descriptor `json:"outputs"`
}

// export adds key's outputs, by slot, to the handoff at directory.
func export(directory, key, task string, outputs map[string]string) error {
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

// Result returns key's handed result.
func (h *Handoff) Result(key string) (HandedResult, bool) {
	h.mu.Lock()
	defer h.mu.Unlock()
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
