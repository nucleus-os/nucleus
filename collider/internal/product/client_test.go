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

// refusingTarget fails its first uploads with status after reading part
// of their body, as a registry that refuses or drops a write would.
type refusingTarget struct {
	oras.Target
	status   int
	refusals int
	pushed   string
}

func (target *refusingTarget) Push(_ context.Context, _ oci.Descriptor, content io.Reader) error {
	// The HTTP client closes an upload's body once it has sent it.
	if closer, ok := content.(io.Closer); ok {
		defer closer.Close()
	}
	if target.refusals > 0 {
		target.refusals--
		io.CopyN(io.Discard, content, 3)
		return &errcode.ErrorResponse{StatusCode: target.status}
	}
	data, err := io.ReadAll(content)
	target.pushed = string(data)
	return err
}

// An upload the registry rate-limits or fails with a server error starts
// over; one it rejects outright fails.
func TestRefusedUploadsStartOver(t *testing.T) {
	path := filepath.Join(t.TempDir(), "out")
	if err := os.WriteFile(path, []byte("payload"), 0644); err != nil {
		t.Fatal(err)
	}
	output := Output{Path: path, MediaType: "application/octet-stream"}
	for _, status := range []int{http.StatusTooManyRequests, http.StatusGatewayTimeout, http.StatusBadGateway} {
		target := &refusingTarget{status: status, refusals: 2}
		if _, err := pushFile(context.Background(), target, output); err != nil {
			t.Fatalf("status %d: %v", status, err)
		}
		if target.refusals != 0 || target.pushed != "payload" {
			t.Fatalf("status %d: pushed %q with %d refusals left", status, target.pushed, target.refusals)
		}
	}
	rejecting := &refusingTarget{status: http.StatusForbidden, refusals: 1}
	if _, err := pushFile(context.Background(), rejecting, output); err == nil {
		t.Fatal("a forbidden upload was repeated until it succeeded")
	}
}
