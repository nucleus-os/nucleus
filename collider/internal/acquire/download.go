package acquire

import (
	"context"
	"crypto/sha256"
	"crypto/sha512"
	"encoding/hex"
	"errors"
	"fmt"
	"hash"
	"io"
	"math/rand/v2"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
)

// Section is the account cache section that holds fetched files, each
// under its pin.
const Section = "downloads"

// digest returns the hash a pin names by its length: SHA-256, or the SHA-512
// a package registry publishes, each in hexadecimal.
func digest(sum string) (hash.Hash, string, error) {
	decoded, err := hex.DecodeString(sum)
	switch {
	case err == nil && len(decoded) == sha256.Size:
		return sha256.New(), "sha256", nil
	case err == nil && len(decoded) == sha512.Size:
		return sha512.New(), "sha512", nil
	}
	return nil, "", fmt.Errorf("invalid pinned SHA-256 or SHA-512 %q", sum)
}

// Fetch leases a file pinned by its SHA-256 or SHA-512 in the account
// cache's downloads, fetching it on a miss. The caller reads it at the
// lease's path and releases the lease when done.
func Fetch(ctx context.Context, url, sum string) (cache.Lease, error) {
	store, err := cache.Open(Section)
	if err != nil {
		return cache.Lease{}, err
	}
	return FetchIn(ctx, store, url, sum)
}

// FetchIn verifies a pinned download in the caller's content store.
func FetchIn(ctx context.Context, store cache.Store, url, sum string) (cache.Lease, error) {
	if _, _, err := digest(sum); err != nil {
		return cache.Lease{}, err
	}
	return store.Use(ctx, sum,
		func(path string) bool { return verify(path, sum) == nil },
		func(staging string) error { return fetch(ctx, url, sum, staging) })
}

// Download stages a verified copy of a pinned file at destination.
func Download(ctx context.Context, url, sum, destination string) error {
	store, err := cache.Open(Section)
	if err != nil {
		return err
	}
	return DownloadIn(ctx, store, url, sum, destination)
}

// DownloadIn stages a verified copy using a caller-selected download cache.
func DownloadIn(ctx context.Context, store cache.Store, url, sum, dest string) error {
	lease, err := FetchIn(ctx, store, url, sum)
	if err != nil {
		return err
	}
	defer lease.Release()
	return copyVerified(lease.Path, sum, dest)
}

func verify(path, sum string) error {
	file, err := os.Open(path)
	if err != nil {
		return err
	}
	defer file.Close()
	hash, algorithm, err := digest(sum)
	if err != nil {
		return err
	}
	if _, err := io.Copy(hash, file); err != nil {
		return err
	}
	if hex.EncodeToString(hash.Sum(nil)) != sum {
		return fmt.Errorf("%s does not match %s:%s", path, algorithm, sum)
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

// atOnce is how many files Each fetches at a time: few enough that an
// origin does not limit the caller's rate.
const atOnce = 4

// client keeps a connection to an origin open for each fetch Each makes at
// once, where the default keeps two and opens the rest again every time.
var client = func() *http.Client {
	transport := http.DefaultTransport.(*http.Transport).Clone()
	transport.MaxIdleConnsPerHost = atOnce
	return &http.Client{Transport: transport}
}()

// Each calls fetch for every item, a few at a time. The first failure ends
// the rest and is returned: an origin that limits the caller's rate is not
// asked for what remains.
func Each[T any](ctx context.Context, items []T, fetch func(context.Context, T) error) error {
	ctx, cancel := context.WithCancelCause(ctx)
	defer cancel(nil)
	var group sync.WaitGroup
	pending := make(chan T)
	for range atOnce {
		group.Go(func() {
			for item := range pending {
				if ctx.Err() != nil {
					continue
				}
				if err := fetch(ctx, item); err != nil {
					cancel(err)
				}
			}
		})
	}
	for _, item := range items {
		pending <- item
	}
	close(pending)
	group.Wait()
	return context.Cause(ctx)
}

// Read returns a document no digest pins, such as an index whose signature
// its caller checks, asking again as Fetch does. It refuses a document of
// more than limit bytes.
func Read(ctx context.Context, url string, limit int64) ([]byte, error) {
	var data []byte
	err := persist(ctx, func() error {
		return get(ctx, url, func(body io.Reader) (err error) {
			data, err = io.ReadAll(io.LimitReader(body, limit+1))
			return err
		})
	})
	if err == nil && int64(len(data)) > limit {
		return nil, fmt.Errorf("download %s: more than %d bytes", url, limit)
	}
	return data, err
}

// fetch downloads a pinned file. An absent file and bytes that miss their
// pin fail at once.
func fetch(ctx context.Context, url, sum, destination string) error {
	return persist(ctx, func() error {
		return get(ctx, url, func(body io.Reader) error { return writeVerified(body, sum, destination) })
	})
}

// persist asks again while the origin fails transiently.
func persist(ctx context.Context, once func() error) error {
	pause := firstPause
	for attempt := 1; ; attempt++ {
		err := once()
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

// get asks for url once and gives receive the bytes it serves.
func get(ctx context.Context, url string, receive func(io.Reader) error) error {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return err
	}
	request.Header.Set("User-Agent", agent)
	response, err := client.Do(request)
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
	err = receive(body)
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
	hash, algorithm, err := digest(sum)
	if err != nil {
		return err
	}
	staging, err := os.CreateTemp(filepath.Dir(destination), ".collider-download-*")
	if err != nil {
		return err
	}
	defer os.Remove(staging.Name())
	_, copyErr := io.Copy(io.MultiWriter(staging, hash), input)
	if err := errors.Join(copyErr, staging.Close()); err != nil {
		return err
	}
	if hex.EncodeToString(hash.Sum(nil)) != sum {
		return fmt.Errorf("download does not match %s:%s", algorithm, sum)
	}
	return os.Rename(staging.Name(), destination)
}
