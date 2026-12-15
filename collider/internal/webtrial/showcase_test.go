package webtrial

import (
	"bytes"
	"crypto/sha256"
	"image"
	"image/color"
	"image/draw"
	"image/png"
	"net/http"
	"net/http/httptest"
	"os"
	"testing"
	"time"
)

// Compare just the artwork so hover and focus changes cannot pass as edits.
func checkOrbit(t *testing.T, dir string) {
	t.Helper()
	art := func(name string, bounds image.Rectangle) [32]byte {
		f, err := os.Open(dir + "/" + name + ".png")
		if err != nil {
			t.Fatal(err)
		}
		defer f.Close()
		frame, err := png.Decode(f)
		if err != nil {
			t.Fatal(err)
		}
		if !bounds.In(frame.Bounds()) {
			t.Fatalf("%s: missing print area", name)
		}
		part := image.NewRGBA(bounds)
		draw.Draw(part, bounds, frame, bounds.Min, draw.Src)
		return sha256.Sum256(part.Pix)
	}
	wide := image.Rect(187, 100, 807, 720)
	initial := art("studio", wide)
	seen := map[[32]byte]bool{initial: true}
	for _, name := range []string{"lagoon", "guides", "drag", "keyboard"} {
		key := art(name, wide)
		if seen[key] {
			t.Fatalf("%s: expected a distinct print", name)
		}
		seen[key] = true
	}
	if art("reset", wide) != initial {
		t.Fatal("reset did not restore the initial print")
	}
	narrow := image.Rect(24, 22, 366, 364)
	if art("mobile", narrow) == art("mobile-lagoon", narrow) {
		t.Fatal("palette action did not reach the resized print")
	}
}

// Region checks exclude caret blink, the submission pulse and focus rings.
func checkNotes(t *testing.T, dir string) {
	t.Helper()
	frame := func(name string) image.Image {
		f, err := os.Open(dir + "/" + name + ".png")
		check(t)(err)
		defer f.Close()
		img, err := png.Decode(f)
		check(t)(err)
		return img
	}
	mobile := frame("mobile")
	wide := frame("studio")
	for y := 65; y < 119; y++ {
		for x := 0; x < 108; x++ {
			if color.RGBAModel.Convert(wide.At(922+x, y)) != color.RGBAModel.Convert(mobile.At(258+x, y)) {
				t.Fatal("thumbnail changed across device replacement")
			}
		}
	}
	sun := color.RGBAModel.Convert(mobile.At(329, 86)).(color.RGBA)
	if sun.R < 220 || sun.G < 140 || sun.B > 165 {
		t.Fatalf("missing sunset thumbnail: %v", sun)
	}
	if frame("touch-cancel").At(329, 86) != mobile.At(329, 86) {
		t.Fatal("cancelled touch toggled cover")
	}
	if frame("cancelled").At(329, 86) == mobile.At(329, 86) || frame("reloaded").At(329, 86) != mobile.At(329, 86) {
		t.Fatal("cover cancellation or reloading failed")
	}
	// The final virtual row must be revealed and highlighted in the canvas.
	for _, name := range []string{"match", "keyboard-end"} {
		match := color.RGBAModel.Convert(frame(name).At(322, 778)).(color.RGBA)
		if match.R > 40 || match.G < 70 || match.B < 70 {
			t.Fatalf("%s: missing final row highlight: %v", name, match)
		}
	}
	// The selected moon must also have visible selection coverage in
	// the scaled editor, independently of the input's DOM selection.
	scaled := frame("large-text")
	coverage := 0
	for y := 110; y < 163; y++ {
		for x := 25; x < 210; x++ {
			p := color.RGBAModel.Convert(scaled.At(x, y)).(color.RGBA)
			if p.B > 110 && p.B > p.G && p.G > p.R && p.R < 100 {
				coverage++
			}
		}
	}
	if coverage < 200 {
		t.Fatalf("missing scaled editor selection: %d pixels", coverage)
	}
	added, scrolled := frame("added"), frame("scroll")
	changed := 0
	for y := 340; y < 790; y++ {
		for x := 310; x < 760; x++ {
			if added.At(x, y) != scrolled.At(x, y) {
				changed++
			}
		}
	}
	if changed < 1000 {
		t.Fatal("wheel did not move note content")
	}
}

// Locate the cyan bell against the darker water independently of Swift state.
func checkPelagia(t *testing.T, dir string) {
	t.Helper()
	for _, sample := range []struct {
		name string
		x    int
	}{
		{"pause", 724}, {"guide", 390},
	} {
		f, err := os.Open(dir + "/" + sample.name + ".png")
		check(t)(err)
		frame, err := png.Decode(f)
		f.Close()
		check(t)(err)
		var count, total int
		for y := 100; y < 380; y += 2 {
			for x := 0; x < 1340; x += 2 {
				p := color.RGBAModel.Convert(frame.At(x, y)).(color.RGBA)
				if p.G > 180 && p.B > 180 && p.R < 180 {
					count++
					total += x
				}
			}
		}
		if count < 1000 || total/count < sample.x-100 || total/count > sample.x+100 {
			t.Fatalf("%s: missing cyan bell near x=%d (%d samples, sum %d)", sample.name, sample.x, count, total)
		}
	}
}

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
	return serveApp(src, d, "showcase", "host")
}

// Freeze each preview at launch. Incremental relinks cannot mix an old
// JavaScript loader with a new Wasm module in an open browser.
func asset(path string) http.HandlerFunc {
	data, err := os.ReadFile(path)
	return func(w http.ResponseWriter, r *http.Request) {
		if err != nil {
			http.NotFound(w, r)
			return
		}
		http.ServeContent(w, r, path, time.Time{}, bytes.NewReader(data))
	}
}

func serveApp(src, d, app, script string) http.Handler {
	mux := http.NewServeMux()
	files := map[string]string{
		"/{$}":               src + "/" + app + ".html",
		"/gpu.js":            src + "/gpu.js",
		"/" + script + ".js": src + "/" + script + ".js",
		"/" + app + ".mjs":   d + "/" + applicationPath(app) + ".mjs",
		"/" + app + ".wasm":  d + "/" + applicationPath(app) + ".wasm",
	}
	runtime := d + "/products/web.runtime"
	files["/graphite.js"] = runtime + "/graphite.js"
	files["/canvas.js"] = runtime + "/canvas.js"
	if script == "orbit" {
		files["/runtime.mjs"] = d + "/products/web.javascriptkit/runtime.mjs"
		files["/application.js"] = runtime + "/application.js"
		if app == "notes" {
			files["/document.js"] = runtime + "/document.js"
			files["/services.js"] = runtime + "/services.js"
			files["/notebook.js"] = src + "/notebook.js"
			files["/survey.txt"] = src + "/survey.txt"
		}
	}
	for route, path := range files {
		send := asset(path)
		mux.HandleFunc("GET "+route, func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Cache-Control", "no-store")
			w.Header().Set("Content-Security-Policy", "frame-ancestors 'none'")
			w.Header().Set("Cross-Origin-Resource-Policy", "same-origin")
			send(w, r)
		})
	}
	return mux
}

func TestAssetSnapshot(t *testing.T) {
	path := t.TempDir() + "/demo.js"
	check(t)(os.WriteFile(path, []byte("first"), 0644))
	send := asset(path)
	check(t)(os.WriteFile(path, []byte("second"), 0644))
	response := httptest.NewRecorder()
	send(response, httptest.NewRequest("GET", "/demo.js", nil))
	if response.Body.String() != "first" {
		t.Fatal("running preview changed during rebuild")
	}
}

func TestApplicationRuntime(t *testing.T) {
	dir := t.TempDir()
	check(t)(os.Mkdir(dir+"/products", 0755))
	source, err := os.Getwd()
	check(t)(err)
	check(t)(os.Symlink(source+"/../../../platforms/web/Runtime", dir+"/products/web.runtime"))
	for _, app := range []string{"orbit", "pelagia", "notes"} {
		handler := serveApp("../../../platforms/web/trial", dir, app, "orbit")
		for _, path := range []string{"/graphite.js", "/canvas.js", "/application.js", "/document.js", "/services.js", "/notebook.js"} {
			response := httptest.NewRecorder()
			handler.ServeHTTP(response, httptest.NewRequest("GET", path, nil))
			if app != "notes" && (path == "/document.js" || path == "/services.js" || path == "/notebook.js") {
				if response.Code != 404 {
					t.Fatalf("%s exposed %s", app, path)
				}
				continue
			}
			if response.Code != 200 || response.Header().Get("Cache-Control") != "no-store" {
				t.Fatalf("%s missing fresh %s", app, path)
			}
		}
	}
}

func TestLiveShowcase(t *testing.T) {
	handler := liveShowcase("../../../platforms/web/trial", t.TempDir())
	for path, expected := range map[string]int{"/": 200, "/host.js": 200, "/gpu.js": 200, "/preview.html": 404, "/Showcase.swift": 404} {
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
		send := asset(path)
		mux.HandleFunc("GET "+route, func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Cache-Control", "no-store")
			w.Header().Set("Content-Security-Policy", "default-src 'none'; img-src 'self'; style-src 'unsafe-inline'; frame-ancestors 'none'")
			w.Header().Set("X-Content-Type-Options", "nosniff")
			send(w, r)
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
