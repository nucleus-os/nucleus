package webtrial

import (
	"image/color"
	"image/png"
	"net/http"
	"net/http/httptest"
	"os"
	"testing"
	"time"
)

// Queue completion alone also succeeds when Chrome captures a transparent page.
func checkCapture(t *testing.T, path, stage string, width, height int) {
	t.Helper()
	f, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	img, err := png.Decode(f)
	if err != nil {
		t.Fatal(err)
	}
	if img.Bounds().Dx() != width || img.Bounds().Dy() != height {
		t.Fatalf("unexpected screenshot bounds %v", img.Bounds())
	}
	flat := stage == "probe-clear" || stage == "probe-copy" || stage == "probe-import" ||
		stage == "probe-default" || stage == "probe-headless"
	colors := map[color.RGBA]bool{}
	for y := 0; y < height; y += 10 {
		for x := 0; x < width; x += 10 {
			c := color.RGBAModel.Convert(img.At(x, y)).(color.RGBA)
			if c.A != 255 || flat && (c.R != 32 || c.G != 64 || c.B < 127 || c.B > 128) {
				t.Fatalf("unexpected pixel at %d,%d: %v", x, y, c)
			}
			colors[c] = true
		}
	}
	t.Logf("%s sampled colors: %d", stage, len(colors))
	if !flat && len(colors) < 32 {
		t.Fatal("missing scene detail")
	}
}

func liveShowcase(src, d string) http.Handler {
	mux := http.NewServeMux()
	for route, path := range map[string]string{
		"/{$}":           src + "/showcase.html",
		"/host.js":       src + "/host.js",
		"/showcase.mjs":  d + "/showcase.mjs",
		"/showcase.wasm": d + "/showcase.wasm",
	} {
		mux.HandleFunc("GET "+route, func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Cache-Control", "no-store")
			w.Header().Set("Content-Security-Policy", "frame-ancestors 'none'")
			w.Header().Set("Cross-Origin-Resource-Policy", "same-origin")
			http.ServeFile(w, r, path)
		})
	}
	return mux
}

func TestLiveShowcase(t *testing.T) {
	handler := liveShowcase("../../../platforms/web/trial", t.TempDir())
	for path, expected := range map[string]int{"/": 200, "/host.js": 200, "/preview.html": 404, "/Showcase.swift": 404} {
		response := httptest.NewRecorder()
		handler.ServeHTTP(response, httptest.NewRequest("GET", path, nil))
		if response.Code != expected {
			t.Fatalf("%s returned %d", path, response.Code)
		}
	}
}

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
