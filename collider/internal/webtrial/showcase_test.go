package webtrial

import (
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

// Keep the local preview independent of the WebGPU test host.
func preview(src, d string) http.Handler {
	mux := http.NewServeMux()
	for route, path := range map[string]string{
		"/{$}":           src + "/preview.html",
		"/afterglow.png": d + "/capture/still.png",
		"/tide.png":      d + "/capture/tide.png",
		"/mobile.png":    d + "/capture/mobile.png",
	} {
		mux.HandleFunc("GET "+route, func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Cache-Control", "no-store")
			w.Header().Set("Content-Security-Policy", "default-src 'none'; img-src 'self'; style-src 'unsafe-inline'; frame-ancestors 'none'")
			w.Header().Set("X-Content-Type-Options", "nosniff")
			http.ServeFile(w, r, path)
		})
	}
	return mux
}

func TestPreview(t *testing.T) {
	handler := preview("../../../platforms/web/trial", t.TempDir())
	for _, path := range []string{"/", "/host.js", "/showcase.html", "/showcase.mjs", "/showcase.wasm", "/capture/"} {
		response := httptest.NewRecorder()
		handler.ServeHTTP(response, httptest.NewRequest("GET", path, nil))
		if path == "/" {
			if response.Code != 200 || response.Header().Get("Content-Security-Policy") == "" {
				t.Fatal("missing protected preview")
			}
		} else if response.Code != 404 {
			t.Fatalf("unexpected route %s", path)
		}
	}
}

func serveShowcase(t *testing.T, src, d string) {
	server := http.Server{Addr: "127.0.0.1:8787", Handler: preview(src, d), ReadHeaderTimeout: 5 * time.Second}
	t.Log("Static captures at http://localhost:8787/")
	t.Fatal(server.ListenAndServe())
}
