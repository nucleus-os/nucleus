package product

import (
	"context"
	"encoding/json"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/google/go-containerregistry/pkg/registry"
	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
)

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

	repository, err := OpenRepository(strings.TrimPrefix(server.URL, "http://")+"/products", nil)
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

	for _, statement := range []string{"first", "second"} {
		bundle := `{"mediaType":"application/vnd.dev.sigstore.bundle.v0.3+json","statement":"` + statement + `"}`
		if err := AttachProof(ctx, repository, []byte(bundle), []digest.Digest{product.Digest}); err != nil {
			t.Fatalf("attaching the %s proof: %v", statement, err)
		}
	}
	if deletions != 0 {
		t.Fatalf("publishing asked the registry to delete %d manifests", deletions)
	}
	referrers := 0
	if err := repository.Referrers(ctx, product, "", func(found []oci.Descriptor) error {
		referrers += len(found)
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	if referrers != 2 {
		t.Fatalf("the product lists %d proofs, want 2", referrers)
	}
}
