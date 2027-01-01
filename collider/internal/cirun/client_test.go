package cirun

import (
	"net/http"
	"testing"
)

type recordRequest struct{ last *http.Request }

func (r *recordRequest) RoundTrip(req *http.Request) (*http.Response, error) {
	r.last = req
	return &http.Response{StatusCode: http.StatusOK, Body: http.NoBody}, nil
}

func TestReadCredentialScope(t *testing.T) {
	const endpoint = "https://api.github.com/repos/bitmeadowhq/bitmeadow/"
	for _, tc := range []struct{ method, url, token, auth string }{
		{"GET", endpoint + "actions/runs", "fixture", "Bearer fixture"},
		{"GET", endpoint + "git/trees/revision", "", ""},
		{"POST", endpoint + "actions/runs", "fixture", "deny"},
		{"GET", "https://api.github.com/repos/fork/bitmeadow/actions/runs", "fixture", "deny"},
		{"GET", "https://ghcr.io/repos/bitmeadowhq/bitmeadow/", "fixture", "deny"},
		{"GET", "http://api.github.com/repos/bitmeadowhq/bitmeadow/", "fixture", "deny"},
	} {
		req, err := http.NewRequestWithContext(t.Context(), tc.method, tc.url, nil)
		if err != nil {
			t.Fatal(err)
		}
		base := new(recordRequest)
		client := readTransport{tc.token, base}
		res, err := client.RoundTrip(req)
		if res != nil {
			res.Body.Close()
		}
		if tc.auth == "deny" {
			if err == nil || base.last != nil {
				t.Errorf("sent %s %s", tc.method, tc.url)
			}
		} else if err != nil || base.last == nil || base.last.Header.Get("Authorization") != tc.auth || req.Header.Get("Authorization") != "" {
			t.Errorf("wrong credential for %s: %v", tc.url, err)
		}
	}
}
