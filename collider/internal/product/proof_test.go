package product

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/google/go-containerregistry/pkg/registry"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
)

func TestBatchDownloadsOneBundleAndRetriesFailure(t *testing.T) {
	handler := registry.New(registry.Logger(log.New(io.Discard, "", 0)))
	var gets atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet && strings.Contains(r.URL.Path, "/blobs/") && gets.Add(1) == 1 {
			http.NotFound(w, r)
			return
		}
		handler.ServeHTTP(w, r)
	}))
	defer server.Close()
	repo, err := OpenRepository(strings.TrimPrefix(server.URL, "http://")+"/products", nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	repo.PlainHTTP = true
	proof, err := stageProof(t.Context(), repo, []byte(`{"mediaType":"application/vnd.dev.sigstore.bundle.v0.3+json","statement":"shared"}`))
	if err != nil {
		t.Fatal(err)
	}
	if err := proof.download.read(t.Context(), repo, proof.layer, &map[string]string{}); err == nil {
		t.Fatal("accepted an unavailable proof")
	}
	var readers sync.WaitGroup
	for range batchLimit {
		readers.Go(func() {
			var data map[string]string
			if err := proof.download.read(t.Context(), repo, proof.layer, &data); err != nil || data["statement"] != "shared" {
				t.Errorf("bundle = %v, %v", data, err)
			}
		})
	}
	readers.Wait()
	if got := gets.Load(); got != 2 {
		t.Fatalf("got %d requests, want a miss and one shared download", got)
	}
	other := proof.layer
	other.Size++
	if err := proof.download.read(t.Context(), repo, other, &map[string]string{}); err == nil {
		t.Fatal("accepted an inconsistent descriptor")
	}
}

// A registry like GHCR: no referrers API, so referrers are listed through a
// tagged index, and manifest deletion is refused. Attaching a second proof to
// a product replaces its referrers index, and the publish still succeeds with
// both proofs listed.
func TestProofsAttachWhereTheRegistryRefusesDeletion(t *testing.T) {
	ctx := context.Background()
	registryHandler := registry.New(registry.Logger(log.New(io.Discard, "", 0)))
	deletions := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodDelete {
			deletions++
			http.Error(w, `{"errors":[{"code":"UNSUPPORTED"}]}`, http.StatusMethodNotAllowed)
			return
		}
		registryHandler.ServeHTTP(w, r)
	}))
	defer server.Close()

	repository, err := OpenRepository(strings.TrimPrefix(server.URL, "http://")+"/products", nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	repository.PlainHTTP = true

	config, err := pushBytes(ctx, repository, oci.MediaTypeEmptyJSON, []byte("{}"))
	if err != nil {
		t.Fatal(err)
	}
	productManifest := oci.Manifest{MediaType: oci.MediaTypeImageManifest, Config: config, Layers: []oci.Descriptor{}}
	productManifest.SchemaVersion = 2
	manifest, err := json.Marshal(productManifest)
	if err != nil {
		t.Fatal(err)
	}
	product, err := pushBytes(ctx, repository, oci.MediaTypeImageManifest, manifest)
	if err != nil {
		t.Fatal(err)
	}

	productManifest.Annotations = map[string]string{"task": "peer"}
	manifest, err = json.Marshal(productManifest)
	if err != nil {
		t.Fatal(err)
	}
	peer, err := pushBytes(ctx, repository, oci.MediaTypeImageManifest, manifest)
	if err != nil {
		t.Fatal(err)
	}
	for _, statement := range []string{"first", "second"} {
		bundle := `{"mediaType":"application/vnd.dev.sigstore.bundle.v0.3+json","statement":"` + statement + `"}`
		proof, err := stageProof(ctx, repository, []byte(bundle))
		if err != nil {
			t.Fatal(err)
		}
		if err := proof.attach(ctx, repository, product.Digest, time.Second, time.Millisecond); err != nil {
			t.Fatalf("attaching the %s proof: %v", statement, err)
		}
		if statement == "first" {
			if err := proof.attach(ctx, repository, peer.Digest, time.Second, time.Millisecond); err != nil {
				t.Fatal(err)
			}
		}
	}
	if deletions != 0 {
		t.Fatalf("publishing asked the registry to delete %d manifests", deletions)
	}
	for i, subject := range []oci.Descriptor{peer, product} {
		referrers := 0
		if err := repository.Referrers(ctx, subject, "", func(found []oci.Descriptor) error {
			referrers += len(found)
			return nil
		}); err != nil {
			t.Fatal(err)
		}
		if referrers != i+1 {
			t.Fatalf("%s lists %d proofs, want %d", subject.Digest, referrers, i+1)
		}
	}
}

// GHCR can answer that a manifest it just accepted does not exist. Attaching
// a proof waits for its subject to resolve rather than failing the publish.
func TestProofAttachesToASubjectTheRegistryShowsLate(t *testing.T) {
	ctx := context.Background()
	registryHandler := registry.New(registry.Logger(log.New(io.Discard, "", 0)))
	var hidden atomic.Int32
	hidden.Store(2)
	var subjectPath atomic.Value
	subjectPath.Store("")
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPut && r.URL.Path == subjectPath.Load().(string) && hidden.Add(-1) >= 0 {
			http.Error(w, `{"errors":[{"code":"MANIFEST_UNKNOWN"}]}`, http.StatusNotFound)
			return
		}
		registryHandler.ServeHTTP(w, r)
	}))
	defer server.Close()
	repository, err := OpenRepository(strings.TrimPrefix(server.URL, "http://")+"/products", nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	repository.PlainHTTP = true
	config, err := pushBytes(ctx, repository, oci.MediaTypeEmptyJSON, []byte("{}"))
	if err != nil {
		t.Fatal(err)
	}
	productManifest := oci.Manifest{MediaType: oci.MediaTypeImageManifest, Config: config, Layers: []oci.Descriptor{}}
	productManifest.SchemaVersion = 2
	manifest, err := json.Marshal(productManifest)
	if err != nil {
		t.Fatal(err)
	}
	product, err := pushBytes(ctx, repository, oci.MediaTypeImageManifest, manifest)
	if err != nil {
		t.Fatal(err)
	}
	subjectPath.Store("/v2/products/manifests/" + product.Digest.String())

	bundle := `{"mediaType":"application/vnd.dev.sigstore.bundle.v0.3+json"}`
	proof, err := stageProof(ctx, repository, []byte(bundle))
	if err != nil {
		t.Fatal(err)
	}
	if err := proof.attach(ctx, repository, product.Digest, time.Second, time.Millisecond); err != nil {
		t.Fatalf("attaching the proof: %v", err)
	}
	if hidden.Load() >= 0 {
		t.Fatalf("the subject never resolved as not found; the test did not exercise the wait")
	}
}

func TestManifestTagReusesProvenBytesAndLookupReadsOnce(t *testing.T) {
	handler := registry.New(registry.Logger(log.New(io.Discard, "", 0)))
	var gets, heads atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.Contains(r.URL.Path, "/manifests/") {
			switch r.Method {
			case http.MethodGet:
				gets.Add(1)
			case http.MethodHead:
				heads.Add(1)
			}
		}
		handler.ServeHTTP(w, r)
	}))
	defer server.Close()
	repo, err := OpenRepository(strings.TrimPrefix(server.URL, "http://")+"/products", nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	repo.PlainHTTP = true
	key := strings.Repeat("c", 64)
	ctx := t.Context()
	tag, _ := taskTag(key)
	if _, _, err := fetchManifest(ctx, repo, tag); !errors.Is(err, ErrMissing) {
		t.Fatalf("missing tag: %v", err)
	}
	gets.Store(0)
	n := &notary{proven: map[string]bool{}}
	subject, err := publish(ctx, repo, n, key, nil)
	if err != nil {
		t.Fatal(err)
	}
	if gets.Load() != 0 {
		t.Fatal("tagging fetched the manifest again")
	}
	heads.Store(0)
	desc, data, err := fetchManifest(ctx, repo, tag)
	if err != nil {
		t.Fatal(err)
	}
	if desc.Digest != subject.Digest || gets.Load() != 1 || heads.Load() != 0 {
		t.Fatalf("digest %v GETs %d HEADs %d", desc.Digest, gets.Load(), heads.Load())
	}
	if _, err := readMetadata(ctx, repo, data, key); err != nil {
		t.Fatal(err)
	}
}
