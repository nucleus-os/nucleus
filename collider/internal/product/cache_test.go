package product

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net"
	"os"
	"path/filepath"
	"syscall"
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

// resettingSource serves a payload whose first transfer the network resets
// partway through.
type resettingSource struct {
	payload []byte
	fetches int
}

func (source *resettingSource) Fetch(context.Context, oci.Descriptor) (io.ReadCloser, error) {
	source.fetches++
	if source.fetches == 1 {
		reset := &net.OpError{Op: "read", Net: "tcp", Err: os.NewSyscallError("read", syscall.ECONNRESET)}
		return io.NopCloser(io.MultiReader(bytes.NewReader(source.payload[:3]), errReader{reset})), nil
	}
	return io.NopCloser(bytes.NewReader(source.payload)), nil
}

type errReader struct{ err error }

func (reader errReader) Read([]byte) (int, error) { return 0, reader.err }

func TestMaterializeCachedFetchesAgainAfterTheNetworkResetsATransfer(t *testing.T) {
	ctx := context.Background()
	root := t.TempDir()
	payload := []byte("payload")
	descriptor, err := oras.PushBytes(ctx, memory.New(), "application/octet-stream", payload)
	if err != nil {
		t.Fatal(err)
	}
	source := &resettingSource{payload: payload}
	out := filepath.Join(root, "output")
	if err := materializeCached(ctx, source, descriptor, out, filepath.Join(root, "cache")); err != nil {
		t.Fatal(err)
	}
	if saved, err := os.ReadFile(out); err != nil || string(saved) != "payload" {
		t.Fatalf("staged %q %v", saved, err)
	}
	if source.fetches != 2 {
		t.Fatalf("fetched %d times, want 2", source.fetches)
	}
}
