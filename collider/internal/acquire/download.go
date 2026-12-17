package acquire

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"math/rand/v2"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/cache"
)

// Fetch leases a file pinned by SHA-256 in the account cache's downloads,
// fetching it on a miss. The caller reads it at the lease's path and
// releases the lease when done.
func Fetch(ctx context.Context, url, sum string) (cache.Lease, error) {
	if decoded, err := hex.DecodeString(sum); err != nil || len(decoded) != sha256.Size {
		return cache.Lease{}, fmt.Errorf("invalid pinned SHA-256 %q", sum)
	}
	store, err := cache.Open("downloads")
	if err != nil {
		return cache.Lease{}, err
	}
	return store.Use(ctx, sum,
		func(path string) bool { return verify(path, sum) == nil },
		func(staging string) error { return fetch(ctx, url, sum, staging) })
}

// Download stages a verified copy of a pinned file at destination.
func Download(ctx context.Context, url, sum, destination string) error {
	lease, err := Fetch(ctx, url, sum)
	if err != nil {
		return err
	}
	defer lease.Release()
	return copyVerified(lease.Path, sum, destination)
}

func verify(path, sum string) error {
	file, err := os.Open(path)
	if err != nil {
		return err
	}
	defer file.Close()
	hash := sha256.New()
	if _, err := io.Copy(hash, file); err != nil {
		return err
	}
	if hex.EncodeToString(hash.Sum(nil)) != sum {
		return fmt.Errorf("%s does not match sha256:%s", path, sum)
	}
	return nil
}

// attempts bounds how often fetch asks for a file while its origin fails
// transiently. firstPause is the wait before the second attempt, and each
// later wait doubles. An origin that names a longer wait gets it, up to
// longestPause: past that the caller is told instead of kept waiting.
const (
	attempts     = 6
	longestPause = time.Minute
)

var firstPause = time.Second

// agent names this client to an origin. Maven Central limits requests that
// carry an HTTP library's default name to a rate a build exceeds.
const agent = "collider"

// transient is a failure the same request may not meet again: the origin is
// overloaded or limits the caller's rate, or the connection broke. after is
// the wait the origin asked for, zero when it named none.
type transient struct {
	err   error
	after time.Duration
}

func (t *transient) Error() string { return t.err.Error() }
func (t *transient) Unwrap() error { return t.err }

// fetch downloads a pinned file, asking again while the origin fails
// transiently. An absent file and bytes that miss their pin fail at once.
func fetch(ctx context.Context, url, sum, destination string) error {
	pause := firstPause
	for attempt := 1; ; attempt++ {
		err := fetchOnce(ctx, url, sum, destination)
		var failure *transient
		if err == nil || !errors.As(err, &failure) {
			return err
		}
		if failure.after > longestPause {
			return fmt.Errorf("%w, and the origin asks for %s before another request", err, failure.after.Round(time.Second))
		}
		if attempt == attempts {
			return fmt.Errorf("%w, after %d attempts", err, attempts)
		}
		// Callers fetch many files from one origin at once, so their
		// waits spread out instead of returning together.
		wait := max(pause, failure.after) + rand.N(pause/2+1)
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(wait):
		}
		pause *= 2
	}
}

func fetchOnce(ctx context.Context, url, sum, destination string) error {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return err
	}
	request.Header.Set("User-Agent", agent)
	response, err := http.DefaultClient.Do(request)
	if err != nil {
		if ctx.Err() != nil {
			return err
		}
		return &transient{err: err}
	}
	defer response.Body.Close()
	switch response.StatusCode {
	case http.StatusOK:
	case http.StatusRequestTimeout, http.StatusTooManyRequests, http.StatusInternalServerError,
		http.StatusBadGateway, http.StatusServiceUnavailable, http.StatusGatewayTimeout:
		return &transient{err: fmt.Errorf("download %s: %s", url, response.Status), after: retryAfter(response)}
	default:
		return fmt.Errorf("download %s: %s", url, response.Status)
	}
	body := &received{reader: response.Body}
	err = writeVerified(body, sum, destination)
	if body.err != nil && ctx.Err() == nil {
		return &transient{err: fmt.Errorf("download %s: %w", url, body.err)}
	}
	return err
}

// retryAfter reads the wait an origin asks for, as seconds or as a time.
func retryAfter(response *http.Response) time.Duration {
	value := response.Header.Get("Retry-After")
	if seconds, err := strconv.Atoi(value); err == nil && seconds > 0 {
		return time.Duration(seconds) * time.Second
	}
	if at, err := http.ParseTime(value); err == nil {
		return max(time.Until(at), 0)
	}
	return 0
}

// received reads a response's bytes and keeps the error that ended them
// early, so a broken connection is told from bytes that miss their pin.
type received struct {
	reader io.Reader
	err    error
}

func (r *received) Read(buffer []byte) (int, error) {
	count, err := r.reader.Read(buffer)
	if err != nil && err != io.EOF {
		r.err = err
	}
	return count, err
}

func copyVerified(source, sum, destination string) error {
	input, err := os.Open(source)
	if err != nil {
		return err
	}
	defer input.Close()
	return writeVerified(input, sum, destination)
}

func writeVerified(input io.Reader, sum, destination string) error {
	staging, err := os.CreateTemp(filepath.Dir(destination), ".collider-download-*")
	if err != nil {
		return err
	}
	defer os.Remove(staging.Name())
	hash := sha256.New()
	_, copyErr := io.Copy(io.MultiWriter(staging, hash), input)
	if err := errors.Join(copyErr, staging.Close()); err != nil {
		return err
	}
	if hex.EncodeToString(hash.Sum(nil)) != sum {
		return fmt.Errorf("download does not match sha256:%s", sum)
	}
	return os.Rename(staging.Name(), destination)
}
