package product

import (
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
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
