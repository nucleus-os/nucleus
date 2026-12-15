package product

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"

	"github.com/sigstore/rekor/pkg/client"
	"github.com/sigstore/rekor/pkg/generated/client/entries"
	"github.com/sigstore/sigstore-go/pkg/root"
	"github.com/sigstore/sigstore-go/pkg/sign"
)

// An attached proof the registry still reports missing is waited for; a
// rejected proof, or one that never appears, fails.
func TestAttachedProofsAreAwaitedUntilVisible(t *testing.T) {
	ctx := context.Background()
	calls := 0
	appearing := func() error {
		calls++
		switch calls {
		case 1:
			return fmt.Errorf("resolve product by digest: %w", ErrMissing)
		case 2:
			return ErrUnproven
		}
		return nil
	}
	if err := waitForProof(ctx, time.Second, time.Millisecond, appearing); err != nil || calls != 3 {
		t.Fatalf("got %v after %d lookups", err, calls)
	}
	rejected := errors.New("certificate identity mismatch")
	calls = 0
	if err := waitForProof(ctx, time.Second, time.Millisecond, func() error { calls++; return rejected }); !errors.Is(err, rejected) || calls != 1 {
		t.Fatalf("a rejection was retried: %v after %d lookups", err, calls)
	}
	if err := waitForProof(ctx, 20*time.Millisecond, 5*time.Millisecond, func() error { return ErrUnproven }); !errors.Is(err, ErrUnproven) {
		t.Fatalf("waited past the limit: %v", err)
	}
}

func TestIDTokenRetriesTheTokenServiceFailingOnItsSide(t *testing.T) {
	for _, test := range []struct {
		name     string
		failures []int
		want     string
		requests int32
	}{
		{"a gateway timeout and an outage", []int{http.StatusGatewayTimeout, http.StatusServiceUnavailable}, "token", 3},
		{"refused credentials", []int{http.StatusUnauthorized}, "", 1},
	} {
		t.Run(test.name, func(t *testing.T) {
			var requests atomic.Int32
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				attempt := int(requests.Add(1)) - 1
				if attempt < len(test.failures) {
					w.WriteHeader(test.failures[attempt])
					return
				}
				_, _ = w.Write([]byte(`{"value":"token"}`))
			}))
			defer server.Close()
			signer := &Signer{job: job{tokenURL: server.URL, token: "request"}}
			token, err := signer.idToken(context.Background())
			if token != test.want || (test.want == "") != (err != nil) {
				t.Fatalf("idToken() = %q, %v; want %q", token, err, test.want)
			}
			if got := requests.Load(); got != test.requests {
				t.Errorf("the token service got %d requests; want %d", got, test.requests)
			}
		})
	}
}

// Exercise the generated client's actual HTTP deadline on a virtual clock.
func TestRekorConflictReadDeadline(t *testing.T) {
	log, err := client.GetRekorClient("https://rekor.invalid")
	if err != nil {
		t.Fatal(err)
	}
	for _, limit := range []time.Duration{signingTimeout * 2, time.Second} {
		synctest.Test(t, func(t *testing.T) {
			ctx, cancel := context.WithTimeout(t.Context(), limit)
			defer cancel()
			params := entries.NewGetLogEntryByUUIDParams().WithEntryUUID("existing")
			params.SetHTTPClient(&http.Client{Transport: dispatch(func(r *http.Request) (*http.Response, error) {
				<-r.Context().Done()
				return nil, r.Context().Err()
			})})
			start := time.Now()
			_, err := (rekorV1Client{log.Entries}).GetLogEntryByUUIDContext(ctx, params)
			if !errors.Is(err, context.DeadlineExceeded) || time.Since(start) != min(limit, signingTimeout) {
				t.Fatalf("conflict read ended after %s: %v", time.Since(start), err)
			}
		})
	}
}

func TestRekorConflictRetriesOnlyTransientReads(t *testing.T) {
	for _, test := range []struct {
		name   string
		status int
		reads  int32
	}{
		{"outage then malformed entry", http.StatusServiceUnavailable, 2},
		{"refused", http.StatusForbidden, 1},
	} {
		t.Run(test.name, func(t *testing.T) {
			var writes, reads atomic.Int32
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				w.Header().Set("Content-Type", "application/json")
				switch {
				case r.Method == http.MethodPost && r.URL.Path == "/api/v1/log/entries":
					writes.Add(1)
					w.Header().Set("Location", "/api/v1/log/entries/existing")
					w.WriteHeader(http.StatusConflict)
					fmt.Fprint(w, "{}")
				case r.Method == http.MethodGet && r.URL.Path == "/api/v1/log/entries/existing":
					if reads.Add(1) == 1 {
						w.WriteHeader(test.status)
						fmt.Fprint(w, "{}")
						return
					}
					fmt.Fprint(w, "invalid entry")
				default:
					t.Errorf("unexpected %s %s", r.Method, r.URL.Path)
					w.WriteHeader(http.StatusBadRequest)
				}
			}))
			defer server.Close()
			log, err := transparencyLog(root.Service{URL: server.URL, MajorAPIVersion: 1})
			if err != nil {
				t.Fatal(err)
			}
			key, err := sign.NewEphemeralKeypair(nil)
			if err != nil {
				t.Fatal(err)
			}
			_, err = sign.Bundle(&sign.DSSEData{Data: []byte("test"), PayloadType: "application/vnd.in-toto+json"}, key,
				sign.BundleOptions{Context: t.Context(), TransparencyLogs: []sign.Transparency{log}})
			if err == nil || writes.Load() != 1 || reads.Load() != test.reads {
				t.Fatalf("got %d writes and %d reads: %v", writes.Load(), reads.Load(), err)
			}
		})
	}
}
