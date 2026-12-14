package product

import (
	"context"
	"errors"
	"io"
	"maps"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"

	"oras.land/oras-go/v2/registry/remote"
	"oras.land/oras-go/v2/registry/remote/auth"
	"oras.land/oras-go/v2/registry/remote/errcode"
	"oras.land/oras-go/v2/registry/remote/retry"

	"github.com/nucleus-os/nucleus/collider/internal/admission"
)

// OpenRepository opens the product repository name with a shared per-job budget.
//
// It keeps a dangling referrers index rather than deleting it. A registry
// without the referrers API, GHCR among them, lists a manifest's referrers
// through an index under a tag, and attaching a proof to a manifest that
// already has one replaces that index. GHCR refuses manifest deletion through
// the registry API, so deleting the replaced index would fail the publish;
// the untagged index is unreachable and the registry's retention collects
// it.
func OpenRepository(name string, credential auth.CredentialFunc, perMinute func() int) (*remote.Repository, error) {
	repository, err := remote.NewRepository(name)
	if err != nil {
		return nil, err
	}
	repository.Client = Client(credential, perMinute)
	repository.SkipReferrersGC = true
	return repository, nil
}

// Client paces individual attempts beneath retry.Transport. This includes
// proof discovery, manifest lookups, blob writes and transfer restarts.
func Client(credential auth.CredentialFunc, perMinute func() int) *auth.Client {
	base := http.DefaultTransport
	if perMinute != nil {
		base = pace(base, func() time.Duration { return time.Minute/time.Duration(perMinute()) + time.Nanosecond })
	}
	return &auth.Client{
		Client:     &http.Client{Transport: &retry.Transport{Base: base, Policy: func() retry.Policy { return registryPolicy }}},
		Header:     http.Header{"User-Agent": {"collider"}},
		Cache:      auth.NewCache(),
		Credential: credential,
	}
}

type priorityKey struct{}

// WithPriority carries the producer's downstream depth through registry
// lookups, transfers, retries and proof delivery.
func WithPriority(ctx context.Context, depth int) context.Context {
	return context.WithValue(ctx, priorityKey{}, depth)
}

// paced grants one start at a time. Hold the turn only until dispatch,
// never while the transport is in flight. Idle time cannot build up a
// burst, and cancelling a queued request leaves no reservation behind.
type paced struct {
	base     http.RoundTripper
	turn     *admission.Queue
	interval func() time.Duration
	next     time.Time
}

// Every other turn goes to the oldest request so a chain of proof
// requests cannot be overtaken indefinitely.
func pace(base http.RoundTripper, interval func() time.Duration) *paced {
	return &paced{base: base, turn: admission.New(1, 1), interval: interval}
}

func (p *paced) RoundTrip(req *http.Request) (*http.Response, error) {
	ctx := req.Context()
	priority, _ := ctx.Value(priorityKey{}).(int)
	queued := time.Now()
	release, err := p.turn.Acquire(ctx, false, priority)
	if err == nil {
		if delay := time.Until(p.next); delay > 0 {
			select {
			case <-time.After(delay):
			case <-ctx.Done():
			}
		}
		if err = ctx.Err(); err == nil {
			p.next = time.Now().Add(p.interval())
		}
		release()
	}
	if err != nil {
		if req.Body != nil {
			req.Body.Close()
		}
		return nil, err
	}
	started := time.Now()
	response, err := p.base.RoundTrip(req)
	if stats, ok := ctx.Value(requestsKey{}).(*Requests); ok {
		elapsed := time.Since(started)
		stats.mu.Lock()
		stats.starts++
		stats.wait += started.Sub(queued)
		stats.headers += elapsed
		stats.mu.Unlock()
	}
	return response, err
}

// registryPolicy retries what oras's default retries (rate limits, request
// timeouts, server errors, dropped connections) for about two minutes,
// waiting the registry's Retry-After when it names one.
var registryPolicy = &retry.GenericPolicy{
	Retryable: retry.DefaultPredicate,
	Backoff:   registryBackoff,
	MinWait:   250 * time.Millisecond,
	MaxWait:   30 * time.Second,
	MaxRetry:  10,
}

var exponential = retry.ExponentialBackoff(500*time.Millisecond, 2, 0.2)

func registryBackoff(attempt int, response *http.Response) time.Duration {
	if response != nil && response.Request != nil {
		class := RetryTransient
		if response.StatusCode == http.StatusTooManyRequests {
			class = RetryThrottled
		}
		countRetry(response.Request.Context(), class)
	}
	if response != nil && response.StatusCode == http.StatusTooManyRequests {
		if wait, ok := retryAfter(response.Header.Get("Retry-After")); ok {
			return wait
		}
	}
	return exponential(attempt, response)
}

// The classes of retry a registry operation counts: a request the registry
// throttled, a request it failed on its own side, and a transfer that
// started over after its stream broke.
const (
	RetryThrottled = "throttled"
	RetryTransient = "transient"
	RetryRestarted = "restarted"
)

// Requests records registry retries and the cost of each paced attempt.
type Requests struct {
	mu      sync.Mutex
	counts  map[string]int
	starts  int
	wait    time.Duration
	headers time.Duration
}

type requestsKey struct{}

type verificationKey struct{}

// MeasureLookup splits the tag and proof requests of a single lookup.
// Polling uses one enclosing counter for the entire wait.
func MeasureLookup(ctx context.Context) (context.Context, *Requests, *Requests) {
	ctx, tag := MeasureRequests(ctx)
	proof := &Requests{counts: map[string]int{}}
	return context.WithValue(ctx, verificationKey{}, proof), tag, proof
}

// MeasureRequests scopes the counters to one operation, including retries.
func MeasureRequests(ctx context.Context) (context.Context, *Requests) {
	stats := &Requests{counts: map[string]int{}}
	return context.WithValue(ctx, requestsKey{}, stats), stats
}

// Dispatch sums time to a paced start and time from dispatch until the
// transport returns headers or an error. Response body reads occur later.
func (stats *Requests) Dispatch() (int, time.Duration, time.Duration) {
	stats.mu.Lock()
	defer stats.mu.Unlock()
	return stats.starts, stats.wait, stats.headers
}

// Counts returns the retries counted so far by class, or nil when none.
func (retries *Requests) Counts() map[string]int {
	retries.mu.Lock()
	defer retries.mu.Unlock()
	if len(retries.counts) == 0 {
		return nil
	}
	return maps.Clone(retries.counts)
}

func countRetry(ctx context.Context, class string) {
	if retries, ok := ctx.Value(requestsKey{}).(*Requests); ok {
		retries.mu.Lock()
		retries.counts[class]++
		retries.mu.Unlock()
	}
}

// retryAfter reads a Retry-After value: whole or fractional seconds, or a Go
// duration such as GHCR's "10.915458ms".
func retryAfter(value string) (time.Duration, bool) {
	value = strings.TrimSpace(value)
	if value == "" {
		return 0, false
	}
	if seconds, err := strconv.ParseFloat(value, 64); err == nil && seconds >= 0 {
		return time.Duration(seconds * float64(time.Second)), true
	}
	if wait, err := time.ParseDuration(value); err == nil && wait >= 0 {
		return wait, true
	}
	return 0, false
}

// transient reports whether a registry transfer failed for a reason a repeat
// can overcome: a 429 or 5xx response, a request that got no response, or a
// stream the network broke, as when the registry's CDN resets a connection
// partway through a payload.
func transient(err error) bool {
	var response *errcode.ErrorResponse
	if errors.As(err, &response) {
		return retriedStatus(response.StatusCode)
	}
	var status *statusError
	if errors.As(err, &status) {
		return retriedStatus(status.code)
	}
	if errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
		return false
	}
	var request *url.Error
	var network *net.OpError
	return errors.As(err, &request) || errors.As(err, &network) || errors.Is(err, io.ErrUnexpectedEOF)
}

// retriedStatus reports whether an HTTP status is worth another attempt:
// the service was throttling or failed on its own side.
func retriedStatus(code int) bool {
	return code == http.StatusTooManyRequests || code >= http.StatusInternalServerError
}

// statusError is a non-OK HTTP response from a service other than the
// registry, kept typed so a retry can read its status.
type statusError struct {
	action string
	status string
	code   int
}

func (err *statusError) Error() string { return err.action + ": " + err.status }

// whileTransient repeats a registry transfer while it fails transiently.
// The client's transport retries a request but cannot replay a streamed
// request body or resume a response body it was reading, so an upload or a
// payload download starts over here instead; every transfer is
// content-addressed and verified, so repeating one is harmless.
func whileTransient(ctx context.Context, transfer func() error) error {
	for attempt := 0; ; attempt++ {
		err := transfer()
		if !transient(err) || ctx.Err() != nil || attempt == registryPolicy.MaxRetry {
			return err
		}
		countRetry(ctx, RetryRestarted)
		timer := time.NewTimer(min(exponential(attempt, nil), registryPolicy.MaxWait))
		select {
		case <-ctx.Done():
			timer.Stop()
			return ctx.Err()
		case <-timer.C:
		}
	}
}
