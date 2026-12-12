package product

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"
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
