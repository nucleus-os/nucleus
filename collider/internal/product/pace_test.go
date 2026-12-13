package product

import (
	"context"
	"errors"
	"io"
	"net/http"
	"sync"
	"testing"
	"testing/synctest"
	"time"
)

type dispatch func(*http.Request) (*http.Response, error)

func (d dispatch) RoundTrip(r *http.Request) (*http.Response, error) { return d(r) }

func TestConcurrentRequestBudget(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		start := time.Now()
		at := make(chan time.Duration, 101)
		p := &paced{interval: time.Second, turn: make(chan struct{}, 1), base: dispatch(func(r *http.Request) (*http.Response, error) {
			at <- time.Since(start)
			return &http.Response{StatusCode: 200, Body: http.NoBody}, nil
		})}
		var group sync.WaitGroup
		for range 100 {
			group.Go(func() {
				req, err := http.NewRequestWithContext(t.Context(), "GET", "https://registry.invalid/", nil)
				if err != nil {
					t.Error(err)
					return
				}
				if _, err := p.RoundTrip(req); err != nil {
					t.Error(err)
				}
			})
		}
		synctest.Wait()
		ctx, cancel := context.WithCancel(t.Context())
		req, err := http.NewRequestWithContext(ctx, "GET", "https://registry.invalid/", nil)
		if err != nil {
			t.Fatal(err)
		}
		cancel()
		if _, err := p.RoundTrip(req); !errors.Is(err, context.Canceled) {
			t.Fatalf("queued cancellation: %v", err)
		}
		group.Wait()
		close(at)
		count := 0
		for when := range at {
			if when != time.Duration(count)*time.Second {
				t.Errorf("start %d at %s", count, when)
			}
			count++
		}
		if count != 100 {
			t.Fatal(count)
		}
	})
}

func TestExhaustedTransferAndIntegrityFailure(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		ctx, counts := CountRetries(t.Context())
		attempts := 0
		start := time.Now()
		err := whileTransient(ctx, func() error { attempts++; return io.ErrUnexpectedEOF })
		if !errors.Is(err, io.ErrUnexpectedEOF) || attempts != registryPolicy.MaxRetry+1 || counts.Counts()[RetryRestarted] != registryPolicy.MaxRetry ||
			time.Since(start) > time.Duration(registryPolicy.MaxRetry)*registryPolicy.MaxWait {
			t.Fatalf("exhausted after %d tries: %v", attempts, err)
		}
		attempts = 0
		mismatch := errors.New("digest mismatch")
		err = whileTransient(ctx, func() error { attempts++; return mismatch })
		if !errors.Is(err, mismatch) || attempts != 1 {
			t.Fatalf("retried integrity error %d times", attempts)
		}
	})
}
