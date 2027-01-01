package runstore

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

// service fakes the results service and its blob storage as the artifact
// actions use them.
type service struct {
	mu        sync.Mutex
	blocks    map[string][]byte
	blobs     map[string][]byte
	artifacts map[string]bool
	url       string
}

func (fake *service) ServeHTTP(writer http.ResponseWriter, request *http.Request) {
	fake.mu.Lock()
	defer fake.mu.Unlock()
	if blob, ok := strings.CutPrefix(request.URL.Path, "/blob/"); ok {
		switch request.URL.Query().Get("comp") {
		case "block":
			body, _ := io.ReadAll(request.Body)
			fake.blocks[blob+request.URL.Query().Get("blockid")] = body
			writer.WriteHeader(http.StatusCreated)
		case "blocklist":
			body, _ := io.ReadAll(request.Body)
			var assembled []byte
			for _, part := range strings.Split(string(body), "<Latest>")[1:] {
				id, _, _ := strings.Cut(part, "</Latest>")
				assembled = append(assembled, fake.blocks[blob+id]...)
			}
			fake.blobs[blob] = assembled
			writer.WriteHeader(http.StatusCreated)
		default:
			writer.Write(fake.blobs[blob])
		}
		return
	}
	if request.Header.Get("Authorization") != "Bearer "+testToken {
		http.Error(writer, "unauthorized", http.StatusUnauthorized)
		return
	}
	var body map[string]any
	json.NewDecoder(request.Body).Decode(&body)
	name, _ := body["name"].(string)
	if body["workflow_run_backend_id"] != "run" {
		http.Error(writer, "wrong run", http.StatusBadRequest)
		return
	}
	reply := map[string]any{}
	switch filepath.Base(request.URL.Path) {
	case "CreateArtifact":
		if fake.artifacts[name] {
			http.Error(writer, `{"code":"already_exists"}`, http.StatusConflict)
			return
		}
		reply = map[string]any{"ok": true, "signed_upload_url": fake.url + "/blob/" + name + "?sig=1"}
	case "FinalizeArtifact":
		fake.artifacts[name] = true
		reply = map[string]any{"ok": true, "artifact_id": "1"}
	case "ListArtifacts":
		var artifacts []map[string]any
		filter, _ := body["name_filter"].(string)
		if fake.artifacts[filter] {
			artifacts = append(artifacts, map[string]any{
				"workflow_run_backend_id": "run", "workflow_job_run_backend_id": "other", "name": filter,
				"created_at": time.Now().UTC().Format(time.RFC3339),
			})
		}
		reply = map[string]any{"artifacts": artifacts}
	case "GetSignedArtifactURL":
		reply = map[string]any{"signed_url": fake.url + "/blob/" + name + "?sig=2"}
	}
	json.NewEncoder(writer).Encode(reply)
}

var testToken = "header." + base64.RawURLEncoding.EncodeToString([]byte(`{"scp":"Actions.Example Actions.Results:run:job"}`)) + ".signature"

// A file one job stores is what another job of the run reads; a second
// store of the name keeps the first.
func TestJobsOfARunExchangeFiles(t *testing.T) {
	fake := &service{blocks: map[string][]byte{}, blobs: map[string][]byte{}, artifacts: map[string]bool{}}
	server := httptest.NewServer(fake)
	defer server.Close()
	fake.url = server.URL
	store, err := New(server.URL, testToken, server.Client())
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	directory := t.TempDir()
	if found, err := store.Get(ctx, "product-a", filepath.Join(directory, "missing")); err != nil || found {
		t.Fatalf("found an absent artifact: %v %v", found, err)
	}
	content := bytes.Repeat([]byte("bitmeadow"), blockSize/7+3)
	path := filepath.Join(directory, "product")
	if err := os.WriteFile(path, content, 0644); err != nil {
		t.Fatal(err)
	}
	if err := store.Put(ctx, "product-a", path); err != nil {
		t.Fatal(err)
	}
	other := filepath.Join(directory, "other")
	os.WriteFile(other, []byte("different"), 0644)
	if err := store.Put(ctx, "product-a", other); err != nil {
		t.Fatal(err)
	}
	copied := filepath.Join(directory, "copied")
	if found, err := store.Get(ctx, "product-a", copied); err != nil || !found {
		t.Fatalf("got %v %v", found, err)
	}
	if data, _ := os.ReadFile(copied); !bytes.Equal(data, content) {
		t.Fatalf("read %d bytes, stored %d", len(data), len(content))
	}
	if _, err := New(server.URL, "not-a-token", server.Client()); err == nil {
		t.Fatal("accepted a token without an Actions.Results scope")
	}
}
