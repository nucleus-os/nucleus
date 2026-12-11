package product

import (
	"context"
	"errors"
	"io"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"oras.land/oras-go/v2/registry/remote"
	"oras.land/oras-go/v2/registry/remote/auth"
	"oras.land/oras-go/v2/registry/remote/errcode"
	"oras.land/oras-go/v2/registry/remote/retry"
)

// OpenRepository opens the product repository name with Client(credential).
//
// It keeps a dangling referrers index rather than deleting it. A registry
// without the referrers API, GHCR among them, lists a manifest's referrers
// through an index under a tag, and attaching a proof to a manifest that
// already has one replaces that index. GHCR refuses manifest deletion through
// the registry API, so deleting the replaced index would fail the publish;
// the untagged index is unreachable and the registry's retention collects
// it.
func OpenRepository(name string, credential auth.CredentialFunc) (*remote.Repository, error) {
	repository, err := remote.NewRepository(name)
	if err != nil {
		return nil, err
	}
	repository.Client = Client(credential)
	repository.SkipReferrersGC = true
	return repository, nil
}

// Client is the registry client every product command shares, authenticated
// by credential when it writes. It rides out a registry's rate limit: a run
// publishing hundreds of framework products at once exceeds GHCR's 2000
// requests a minute, and a rejected request waits out the Retry-After the
// registry names rather than failing the task.
func Client(credential auth.CredentialFunc) *auth.Client {
	return &auth.Client{
		Client:     &http.Client{Transport: &retry.Transport{Base: http.DefaultTransport, Policy: func() retry.Policy { return registryPolicy }}},
		Header:     http.Header{"User-Agent": {"collider"}},
		Cache:      auth.NewCache(),
		Credential: credential,
	}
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
	if response != nil && response.StatusCode == http.StatusTooManyRequests {
		if wait, ok := retryAfter(response.Header.Get("Retry-After")); ok {
			return wait
		}
	}
	return exponential(attempt, response)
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
		timer := time.NewTimer(min(exponential(attempt, nil), registryPolicy.MaxWait))
		select {
		case <-ctx.Done():
			timer.Stop()
			return ctx.Err()
		case <-timer.C:
		}
	}
}
