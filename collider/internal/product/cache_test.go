package product

import (
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"

	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2"
	"oras.land/oras-go/v2/content/memory"
)

type offlineSource struct{}

func (offlineSource) Fetch(context.Context, oci.Descriptor) (io.ReadCloser, error) {
	return nil, errors.New("unexpected remote payload request")
}

func TestMaterializeCachedReusesVerifiedPayloadAndRejectsCorruption(t *testing.T) {
	ctx := context.Background()
	root := t.TempDir()
	store := memory.New()
	descriptor, err := oras.PushBytes(ctx, store, "application/octet-stream", []byte("payload"))
	if err != nil {
		t.Fatal(err)
	}
	cache := filepath.Join(root, "cache")
	out := filepath.Join(root, "output")
	if err := materializeCached(ctx, store, descriptor, out, cache); err != nil {
		t.Fatal(err)
	}
	if err := materializeCached(ctx, offlineSource{}, descriptor, out, cache); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(cache, descriptor.Digest.Encoded()), []byte("damaged"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := materializeCached(ctx, offlineSource{}, descriptor, out, cache); err == nil {
		t.Fatal("accepted corrupt cached payload")
	}
	if saved, err := os.ReadFile(out); err != nil || string(saved) != "payload" {
		t.Fatalf("failed fetch changed the previous output: %q %v", saved, err)
	}
}

func TestPrunePreservesLeasedPayload(t *testing.T) {
	root := t.TempDir()
	blob := filepath.Join(root, strings.Repeat("a", 64))
	if err := os.WriteFile(blob, []byte("payload"), 0600); err != nil {
		t.Fatal(err)
	}
	lease, err := os.Create(blob + ".lock")
	if err != nil {
		t.Fatal(err)
	}
	defer lease.Close()
	if err := lockBlob(context.Background(), lease); err != nil {
		t.Fatal(err)
	}
	if err := prunePayloads(root, 0); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(blob); err != nil {
		t.Fatalf("active payload was removed: %v", err)
	}
	if err := lease.Close(); err != nil {
		t.Fatal(err)
	}
	if err := prunePayloads(root, 0); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(blob); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("idle payload was not collected: %v", err)
	}
}
