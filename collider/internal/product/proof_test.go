package product

import (
	"encoding/json"
	"errors"
	digest "github.com/opencontainers/go-digest"
	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"

	"github.com/google/go-containerregistry/pkg/registry"
)

func TestSignedResultRejectsSubstitution(t *testing.T) {
	m := Metadata{TaskKey: strings.Repeat("a", 64), Outputs: map[string]oci.Descriptor{"tree": {MediaType: "application/octet-stream", Digest: digest.FromString("data"), Size: 4}}}
	n := &notary{proven: map[string]bool{}}
	subject, err := m.subject()
	if err != nil {
		t.Fatal(err)
	}
	proof, _ := n.sign(subject)
	data, err := m.encode(proof)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := n.verify(oci.Descriptor{}, data); err != nil {
		t.Fatal(err)
	}
	for name, mutate := range map[string]func(*oci.Manifest){
		"key":       func(v *oci.Manifest) { v.Annotations[keyAnnotation] = strings.Repeat("b", 64) },
		"proof":     func(v *oci.Manifest) { delete(v.Annotations, bundleAnnotation) },
		"slot":      func(v *oci.Manifest) { v.Layers[0].Annotations[slotAnnotation] = "another" },
		"digest":    func(v *oci.Manifest) { v.Layers[0].Digest = digest.FromString("fake") },
		"size":      func(v *oci.Manifest) { v.Layers[0].Size++ },
		"duplicate": func(v *oci.Manifest) { v.Layers = append(v.Layers, v.Layers[0]) },
		"config":    func(v *oci.Manifest) { v.Config.Size++ },
		"external":  func(v *oci.Manifest) { v.Layers[0].URLs = []string{"https://example.org"} },
	} {
		var v oci.Manifest
		if err := json.Unmarshal(data, &v); err != nil {
			t.Fatal(err)
		}
		mutate(&v)
		tampered, err := json.Marshal(v)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := n.verify(oci.Descriptor{}, tampered); err == nil {
			t.Errorf("accepted changed %s", name)
		}
	}
}

func TestConcurrentAndWarmUploads(t *testing.T) {
	handler := registry.New(registry.Logger(log.New(io.Discard, "", 0)))
	var heads, writes atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.Method {
		case http.MethodHead:
			heads.Add(1)
		case http.MethodPut:
			writes.Add(1)
		}
		handler.ServeHTTP(w, r)
	}))
	defer server.Close()
	repo, err := OpenRepository(strings.TrimPrefix(server.URL, "http://")+"/products", nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	repo.PlainHTTP = true
	path := filepath.Join(t.TempDir(), "payload")
	if err := os.WriteFile(path, []byte("payload"), 0600); err != nil {
		t.Fatal(err)
	}
	outputs := map[string]Output{"tree": {Path: path, MediaType: "application/octet-stream", Digest: digest.FromString("payload")}}
	for job := 1; job <= 2; job++ {
		uploads := NewUploads(repo)
		var group sync.WaitGroup
		for i := range 16 {
			group.Go(func() {
				if _, err := uploads.Stage(t.Context(), digest.FromBytes([]byte{byte(i)}).Encoded(), outputs); err != nil {
					t.Error(err)
				}
			})
		}
		group.Wait()
		if heads.Load() != int32(2*job) || writes.Load() != 2 {
			t.Fatalf("job %d: %d HEADs and %d writes", job, heads.Load(), writes.Load())
		}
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
	if _, err := n.verify(desc, data); err != nil {
		t.Fatal(err)
	}
}
