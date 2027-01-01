package product

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"

	"github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
)

// A local result is a task's outputs this account executed and did not
// publish. Its payloads share the account's payload cache with fetched
// products, and its index, an entry of the cache's results, maps the task
// key to their descriptors. Both follow the cache's leases and budget. A
// local result never reaches the product store.
type LocalResult map[string]oci.Descriptor

// HeldResult is a local result with a lease on every payload it names. No
// product store holds those payloads, so a command that decides to reuse the
// result keeps them from reclamation until it has staged what it reads.
type HeldResult struct {
	Outputs LocalResult
	leases  map[string]cache.Lease
}

// Materialize stages the payload of slot at destination.
func (held HeldResult) Materialize(ctx context.Context, slot, destination string) error {
	lease, ok := held.leases[slot]
	if !ok {
		return fmt.Errorf("the local result has no output %q", slot)
	}
	return Materialize(ctx, cachedBlob(lease.Path), held.Outputs[slot], destination)
}

// Release ends the leases.
func (held HeldResult) Release() {
	for _, lease := range held.leases {
		lease.Release()
	}
}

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

// Presence says whether the account holds a key's local result.
type Presence int

const (
	// Absent: the account holds no result for the key.
	Absent Presence = iota
	// Evicted: it holds one, and the cache has since reclaimed a payload.
	Evicted
	// Present: the result and every payload it names are cached.
	Present
)

// LoadLocal returns key's local result, holding its payloads, when every
// payload it names is still cached, and otherwise whether the account holds
// a result that names a payload the cache reclaimed. The caller releases
// what it is given.
func LoadLocal(ctx context.Context, key string) (HeldResult, Presence, error) {
	payloads, results, err := localRoots()
	if err != nil {
		return HeldResult{}, Absent, err
	}
	return loadLocal(ctx, payloads, results, key)
}

// indexName names key's entry in the results.
func indexName(key string) string { return key + ".json" }

func saveLocal(ctx context.Context, payloads, results, key string, outputs map[string]string) (LocalResult, error) {
	result := make(LocalResult, len(outputs))
	// The payloads stay leased until the index names them, so no result is
	// recorded already missing one.
	var admitted []cache.Lease
	defer func() {
		for _, lease := range admitted {
			lease.Release()
		}
	}()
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
		// The cache copies the payload, which keeps the caller's file.
		lease, err := leaseCached(ctx, cachedBlob(path), result[slot], payloads)
		if err != nil {
			return nil, fmt.Errorf("admit %s: %w", slot, err)
		}
		admitted = append(admitted, lease)
	}
	data, err := json.Marshal(result)
	if err != nil {
		return nil, err
	}
	// A result of the same key replaces the one recorded: two executions of
	// a measurement differ, and either is the key's result.
	index, err := cache.At(results).Use(ctx, indexName(key),
		func(path string) bool {
			recorded, err := os.ReadFile(path)
			return err == nil && bytes.Equal(recorded, data)
		},
		func(staging string) error { return os.WriteFile(staging, data, 0600) })
	if err != nil {
		return nil, fmt.Errorf("record the result: %w", err)
	}
	index.Release()
	return result, nil
}

// Recorded returns the digests of the outputs the account recorded for key,
// by slot, whether or not it still holds their payloads, or none.
func Recorded(ctx context.Context, key string) (LocalResult, error) {
	_, results, err := localRoots()
	if err != nil {
		return nil, err
	}
	return recorded(ctx, results, key)
}

func recorded(ctx context.Context, results, key string) (LocalResult, error) {
	var result LocalResult
	// An index that does not read as one is no result: the task executes,
	// and what it saves replaces the index.
	index, found, err := cache.At(results).Find(ctx, indexName(key), func(path string) bool {
		data, err := os.ReadFile(path)
		if err != nil || json.Unmarshal(data, &result) != nil {
			return false
		}
		for _, descriptor := range result {
			if descriptor.Digest.Validate() != nil || descriptor.Digest.Algorithm() != digest.SHA256 {
				return false
			}
		}
		return true
	})
	if err != nil || !found {
		return nil, err
	}
	index.Release()
	return result, nil
}

func loadLocal(ctx context.Context, payloads, results, key string) (HeldResult, Presence, error) {
	result, err := recorded(ctx, results, key)
	if err != nil || result == nil {
		return HeldResult{}, Absent, err
	}
	held := HeldResult{Outputs: result, leases: make(map[string]cache.Lease, len(result))}
	for slot, descriptor := range result {
		lease, found, err := cache.At(payloads).Find(ctx, descriptor.Digest.Encoded(), func(path string) bool {
			info, err := os.Stat(path)
			return err == nil && info.Mode().IsRegular() && info.Size() == descriptor.Size
		})
		if err != nil || !found {
			// A reclaimed payload makes the result a miss.
			held.Release()
			return HeldResult{}, Evicted, err
		}
		held.leases[slot] = lease
	}
	if err := ctx.Err(); err != nil {
		held.Release()
		return HeldResult{}, Absent, err
	}
	return held, Present, nil
}
