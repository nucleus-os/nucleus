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

func newPaced(base http.RoundTripper, interval time.Duration) *paced {
	return pace(base, func() time.Duration { return interval })
}

func TestFasterPacingRespectsPreviousGrant(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		interval := time.Second
		start := time.Now()
		p := pace(dispatch(func(*http.Request) (*http.Response, error) {
			return &http.Response{StatusCode: 200, Body: http.NoBody}, nil
		}), func() time.Duration { return interval })
		for _, want := range []time.Duration{0, time.Second, 1500 * time.Millisecond} {
			req, _ := http.NewRequestWithContext(t.Context(), "GET", "https://registry.invalid/", nil)
			resp, err := p.RoundTrip(req)
			if err != nil {
				t.Fatal(err)
			}
			resp.Body.Close()
			if time.Since(start) != want {
				t.Fatalf("dispatched at %s, want %s", time.Since(start), want)
			}
			interval = time.Second / 2
		}
	})
}

type dispatch func(*http.Request) (*http.Response, error)

func (d dispatch) RoundTrip(r *http.Request) (*http.Response, error) { return d(r) }

func TestConcurrentRequestBudget(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		start := time.Now()
		at := make(chan time.Duration, 101)
		p := newPaced(dispatch(func(r *http.Request) (*http.Response, error) {
			at <- time.Since(start)
			return &http.Response{StatusCode: 200, Body: http.NoBody}, nil
		}), time.Second)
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

func pacedRequests(t *testing.T) func(context.Context, string) {
	p := newPaced(dispatch(func(*http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: 200, Body: http.NoBody}, nil
	}), time.Second)
	return func(ctx context.Context, method string) {
		t.Helper()
		req, err := http.NewRequestWithContext(ctx, method, "https://registry.invalid/", nil)
		if err != nil {
			t.Error(err)
			return
		}
		if _, err := p.RoundTrip(req); err != nil {
			t.Error(err)
		}
	}
}

func TestPacingSeparatesDispatchWaitFromTransportTime(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		ctx, stats := MeasureRequests(t.Context())
		p := newPaced(dispatch(func(*http.Request) (*http.Response, error) {
			time.Sleep(100 * time.Millisecond)
			return &http.Response{StatusCode: http.StatusOK, Body: http.NoBody}, nil
		}), time.Second)
		for range 3 {
			req, err := http.NewRequestWithContext(ctx, "GET", "https://registry.invalid/", nil)
			if err != nil {
				t.Fatal(err)
			}
			resp, err := p.RoundTrip(req)
			if err != nil {
				t.Fatal(err)
			}
			resp.Body.Close()
		}
		n, waited, headers := stats.Dispatch()
		if n != 3 || waited != 1800*time.Millisecond || headers != 300*time.Millisecond {
			t.Fatalf("%d starts, waited %s, transport %s", n, waited, headers)
		}
	})
}

func TestProducerCanPublishAheadOfQueuedLeaves(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		for _, depth := range []int{0, 1} {
			start := time.Now()
			send := pacedRequests(t)
			var leaves sync.WaitGroup
			for range 100 {
				leaves.Go(func() { send(t.Context(), "PUT") })
			}
			synctest.Wait()
			// The producer joins a saturated queue and needs four
			// sequential requests to make its product visible.
			for range 4 {
				send(WithPriority(t.Context(), depth), "PUT")
			}
			ready := time.Since(start)
			leaves.Wait()
			if (depth == 0 && ready != 103*time.Second) || (depth == 1 && ready > 8*time.Second) {
				t.Errorf("depth %d: producer ready after %s", depth, ready)
			}
			if elapsed := time.Since(start); elapsed != 103*time.Second {
				t.Errorf("depth %d: all requests took %s", depth, elapsed)
			}
		}
	})
}

// A runtime prerequisite can have little downstream depth but still
// need several requests to verify a product. Keep four deeper chains
// continuously ready while that reader makes four sequential requests.
func TestVerificationUnderSustainedPublication(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		start := time.Now()
		send := pacedRequests(t)
		const writers = 4
		var group sync.WaitGroup
		for range writers {
			group.Go(func() {
				ctx := WithPriority(t.Context(), 2)
				for range 32 {
					send(ctx, "PUT")
				}
			})
		}
		synctest.Wait()
		for range 4 {
			before := time.Now()
			send(WithPriority(t.Context(), 1), "GET")
			// At most one request per writer was already in line.
			// Reserve at least half the starts for arrival order.
			if wait := time.Since(before); wait > 2*(writers+1)*time.Second {
				t.Errorf("verification request waited %s", wait)
			}
		}
		t.Logf("verified after %s", time.Since(start))
		group.Wait()
		if elapsed := time.Since(start); elapsed != (writers*32+4-1)*time.Second {
			t.Errorf("all requests took %s", elapsed)
		}
	})
}

func TestExhaustedTransferAndIntegrityFailure(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		ctx, counts := MeasureRequests(t.Context())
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
