package bitmeadowrun

import (
	"context"
	"fmt"
	"image/png"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestPreview(t *testing.T) {
	dir := t.TempDir()
	files := map[string]string{"index.html": `<script type="module" src="site.js"></script>`, "site.js": "test", "app.wasm": "bytes"}
	for file, data := range files {
		if err := os.WriteFile(filepath.Join(dir, file), []byte(data), 0644); err != nil {
			t.Fatal(err)
		}
	}
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	client := http.Client{Timeout: 5 * time.Second}
	err := Web(ctx, dir, false, "", func(url string) error {
		defer cancel()
		if !strings.HasPrefix(url, "http://127.0.0.1:") {
			return fmt.Errorf("unexpected binding: %s", url)
		}
		for _, tc := range []struct {
			path, content, cache string
			code                 int
		}{
			{"", "text/html", "no-cache", 200},
			{"site.js", "text/javascript", "immutable", 200},
			{"app.wasm", "application/wasm", "immutable", 200},
			{"check.js", "", "", 404},
			{"../index.html", "", "", 404},
		} {
			resp, err := client.Get(url + tc.path)
			if err != nil {
				return err
			}
			data, err := io.ReadAll(resp.Body)
			resp.Body.Close()
			if err != nil {
				return err
			}
			if resp.StatusCode != tc.code || !strings.HasPrefix(resp.Header.Get("Content-Type"), tc.content) || !strings.Contains(resp.Header.Get("Cache-Control"), tc.cache) {
				t.Errorf("%s: %d %v", tc.path, resp.StatusCode, resp.Header)
			}
			if tc.path == "" && string(data) != files["index.html"] {
				t.Error("normal preview modified HTML")
			}
			if tc.code == 200 && (resp.Header.Get("Cross-Origin-Opener-Policy") != "same-origin" ||
				resp.Header.Get("Cross-Origin-Embedder-Policy") != "require-corp" ||
				resp.Header.Get("Cross-Origin-Resource-Policy") != "same-origin") {
				t.Errorf("%s: missing isolation headers: %v", tc.path, resp.Header)
			}
		}
		req, err := http.NewRequest("GET", url, nil)
		if err != nil {
			return err
		}
		req.Host = "unrelated.example"
		resp, err := client.Do(req)
		if err != nil {
			return err
		}
		resp.Body.Close()
		if resp.StatusCode != 403 {
			t.Error("accepted unrelated Host")
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
}

// TestHeadlessSite requires an explicitly supplied site and a hardware WebGPU host.
func TestHeadlessSite(t *testing.T) {
	site := os.Getenv("BITMEADOW_WEB_CHECK_SITE")
	if site == "" {
		t.Skip("set BITMEADOW_WEB_CHECK_SITE to the built Counter site")
	}
	t.Setenv("TMPDIR", filepath.Join(t.TempDir(), strings.Repeat("long", 30)))
	capture := filepath.Join(t.TempDir(), "counter.png")
	if err := Web(t.Context(), site, true, capture, nil); err != nil {
		t.Fatal(err)
	}
	f, err := os.Open(capture)
	if err != nil {
		t.Fatal(err)
	}
	img, err := png.Decode(f)
	f.Close()
	if err != nil {
		t.Fatal(err)
	}
	var varied bool
	for y := 0; y < img.Bounds().Dy() && !varied; y++ {
		for x := 0; x < img.Bounds().Dx(); x++ {
			if img.At(x, y) != img.At(0, 0) {
				varied = true
				break
			}
		}
	}
	if !varied {
		t.Fatal("Counter canvas is a solid color")
	}
	broken := t.TempDir()
	for file, data := range map[string]string{
		"index.html": `<main hidden></main><aside>Starting</aside><script type="module" src="/site.js"></script>`,
		"site.js":    `document.querySelector("aside").textContent="Invalid Wasm"`,
	} {
		if err := os.WriteFile(filepath.Join(broken, file), []byte(data), 0644); err != nil {
			t.Fatal(err)
		}
	}
	if err := Web(t.Context(), broken, true, "", nil); err == nil || !strings.Contains(err.Error(), "Invalid Wasm") {
		t.Fatalf("missing startup error: %v", err)
	}
}
