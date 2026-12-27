package cirun

import (
	"encoding/hex"
	"errors"
	"net/http"
	"strings"
)

// ReadClient restricts authenticated status reads to this repository,
// including redirects. Only the judge of a run and what waits for its jobs
// use it.
func ReadClient(token string) *http.Client {
	return &http.Client{Transport: readTransport{token, http.DefaultTransport}}
}

type readTransport struct {
	token string
	base  http.RoundTripper
}

func (c readTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	if r.Method != http.MethodGet || r.URL.Scheme != "https" || r.URL.Host != "api.github.com" ||
		!strings.HasPrefix(r.URL.Path, "/repos/"+Repository+"/") {
		return nil, errors.New("unexpected status endpoint")
	}
	if c.token != "" {
		r = r.Clone(r.Context())
		r.Header.Set("Authorization", "Bearer "+c.token)
	}
	return c.base.RoundTrip(r)
}

func validSHA(s string) bool {
	_, err := hex.DecodeString(s)
	return len(s) == 40 && err == nil
}
