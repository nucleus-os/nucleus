package product

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	oci "github.com/opencontainers/image-spec/specs-go/v1"
	"oras.land/oras-go/v2"
	"oras.land/oras-go/v2/registry/remote/errcode"
)

func TestRetryAfterReadsRegistryForms(t *testing.T) {
	for value, want := range map[string]time.Duration{
		"7":           7 * time.Second,
		"7.28":        7280 * time.Millisecond,
		"10.915458ms": 10915458 * time.Nanosecond,
	} {
		if got, ok := retryAfter(value); !ok || got != want {
			t.Errorf("retryAfter(%q) = %v, %v; want %v", value, got, ok, want)
		}
	}
	if _, ok := retryAfter("soon"); ok {
		t.Error("an unreadable Retry-After was read")
	}
}

// A rate-limited upload succeeds once the registry admits it, carrying its
// body again on each attempt.
func TestClientRetriesRateLimitedWrites(t *testing.T) {
	var attempts atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		if attempts.Add(1) < 3 {
			w.Header().Set("Retry-After", "10ms")
			w.WriteHeader(http.StatusTooManyRequests)
			return
		}
		if string(body) != "payload" {
			t.Errorf("attempt %d carried %q", attempts.Load(), body)
		}
		w.WriteHeader(http.StatusCreated)
	}))
	defer server.Close()

	request, err := http.NewRequest(http.MethodPut, server.URL, strings.NewReader("payload"))
	if err != nil {
		t.Fatal(err)
	}
	response, err := Client(nil).Do(request)
	if err != nil {
		t.Fatal(err)
	}
	response.Body.Close()
	if response.StatusCode != http.StatusCreated || attempts.Load() != 3 {
		t.Fatalf("status %d after %d attempts", response.StatusCode, attempts.Load())
	}
}

// rateLimitedTarget refuses its first pushes for the rate limit, reading
// part of each body first as a real upload does.
type rateLimitedTarget struct {
	oras.Target
	refusals int
	pushed   string
}

func (target *rateLimitedTarget) Push(_ context.Context, _ oci.Descriptor, content io.Reader) error {
	// The HTTP client closes an upload's body once it has sent it.
	if closer, ok := content.(io.Closer); ok {
		defer closer.Close()
	}
	if target.refusals > 0 {
		target.refusals--
		io.CopyN(io.Discard, content, 3)
		return &errcode.ErrorResponse{StatusCode: http.StatusTooManyRequests}
	}
	data, err := io.ReadAll(content)
	target.pushed = string(data)
	return err
}

func TestRateLimitedUploadsStartOver(t *testing.T) {
	path := filepath.Join(t.TempDir(), "out")
	if err := os.WriteFile(path, []byte("payload"), 0644); err != nil {
		t.Fatal(err)
	}
	target := &rateLimitedTarget{refusals: 2}
	if _, err := pushFile(context.Background(), target, Output{Path: path, MediaType: "application/octet-stream"}); err != nil {
		t.Fatal(err)
	}
	if target.refusals != 0 || target.pushed != "payload" {
		t.Fatalf("pushed %q with %d refusals left", target.pushed, target.refusals)
	}
}
