package bitmeadowrun

import (
	"bytes"
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"image/png"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync/atomic"
	"syscall"
	"time"
)

type browserReport struct {
	data []byte
	err  error
}

func siteHandler(root *os.Root, host, script string, reports chan<- browserReport, capture bool, measured *atomic.Int64) (http.Handler, error) {
	index, err := root.ReadFile("index.html")
	if err != nil {
		return nil, err
	}
	endpoint := "/" + rand.Text()
	if reports != nil {
		marker := []byte(`<script type="module"`)
		if !bytes.Contains(index, marker) {
			return nil, fmt.Errorf("missing SDK launch script")
		}
		attr := ""
		if capture {
			attr = " data-capture"
		}
		probe := fmt.Sprintf(`<script src="/check.js" data-report="%s"%s></script>`, endpoint, attr)
		index = bytes.Replace(index, marker, append([]byte(probe), marker...), 1)
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Host != host {
			http.Error(w, "unexpected host", http.StatusForbidden)
			return
		}
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Cross-Origin-Opener-Policy", "same-origin")
		w.Header().Set("Cross-Origin-Embedder-Policy", "require-corp")
		w.Header().Set("Cross-Origin-Resource-Policy", "same-origin")
		w.Header().Set("Cache-Control", "no-store")
		if measured != nil && r.URL.Path == endpoint+"/usage" && r.Method == "GET" {
			writeBrowserUsage(w, measured.Load())
			return
		}
		origin := "http://" + host
		if r.TLS != nil {
			origin = "https://" + host
		}
		if reports != nil && r.URL.Path == endpoint && r.Method == "POST" && r.Header.Get("Origin") == origin {
			data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 16<<20))
			if err == nil {
				switch r.Header.Get("Content-Type") {
				case "text/plain":
					err = fmt.Errorf("browser startup: %s", data)
				case "image/png":
					if !capture {
						err = fmt.Errorf("unexpected image")
					} else {
						_, err = png.DecodeConfig(bytes.NewReader(data))
					}
				case "application/octet-stream":
					if capture {
						err = fmt.Errorf("missing canvas capture")
					}
				default:
					err = fmt.Errorf("invalid startup report")
				}
			}
			select {
			case reports <- browserReport{data, err}:
			default:
			}
			w.WriteHeader(http.StatusNoContent)
			return
		}
		if r.Method != "GET" && r.Method != "HEAD" {
			http.Error(w, "method not allowed", 405)
			return
		}
		// Only a document navigation may fall back to the entry page. Keep
		// missing assets and unsafe paths as 404s, including during checks.
		path := strings.TrimPrefix(r.URL.Path, "/")
		deep := filepath.IsLocal(path) && filepath.Clean(path) == strings.TrimSuffix(path, "/") &&
			filepath.Ext(path) == "" && strings.Contains(r.Header.Get("Accept"), "text/html")
		if r.URL.Path == "/" || r.URL.Path == "/index.html" || deep {
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			w.Header().Set("Cache-Control", "no-cache")
			w.Header().Set("X-Frame-Options", "DENY")
			page := index
			if deep {
				page = bytes.Replace(index, []byte(`src="./`), []byte(`src="/`), 1)
			}
			w.Write(page)
			return
		}
		if r.URL.Path == "/check.js" {
			if reports != nil {
				w.Header().Set("Content-Type", "text/javascript")
				io.WriteString(w, script)
				return
			}
		}
		file := strings.TrimPrefix(r.URL.Path, "/")
		if !filepath.IsLocal(file) || filepath.Clean(file) != file {
			http.NotFound(w, r)
			return
		}
		f, err := root.Open(file)
		if err != nil {
			http.NotFound(w, r)
			return
		}
		defer f.Close()
		st, err := f.Stat()
		if err != nil || !st.Mode().IsRegular() {
			http.NotFound(w, r)
			return
		}
		switch filepath.Ext(file) {
		case ".wasm":
			w.Header().Set("Content-Type", "application/wasm")
		case ".js":
			w.Header().Set("Content-Type", "text/javascript")
		default:
			w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		}
		w.Header().Set("Cache-Control", "public, max-age=31536000, immutable")
		http.ServeContent(w, r, file, st.ModTime(), f)
	}), nil
}

// Web serves a private build until cancellation or checks its first frame
// in a disposable headless Chromium profile. Only the check injects a probe.
func Web(ctx context.Context, site string, check bool, capture string, ready func(string) error) error {
	return serve(ctx, site, checkScript, check, capture != "", false, ready, func(data []byte) error {
		if capture == "" {
			return nil
		}
		return writeCapture(capture, func(w io.Writer) error {
			_, err := w.Write(data)
			return err
		})
	})
}

// Probe runs a private build in a disposable headless Chromium profile with
// script loaded before it. The script posts text for a failure, or its
// record as an octet stream, to the address in its data-report attribute.
func Probe(ctx context.Context, site, script string) ([]byte, error) {
	return probe(ctx, site, script, false)
}

// MeasureWeb opens only the test site, in a disposable window on the
// current physical desktop. The caller schedules this task alone.
func MeasureWeb(ctx context.Context, site, script string) ([]byte, error) {
	if os.Getenv("WAYLAND_DISPLAY") == "" {
		return nil, errors.New("Web measurement needs a physical Wayland display")
	}
	return probe(ctx, site, script, true)
}

func probe(ctx context.Context, site, script string, visible bool) ([]byte, error) {
	var record []byte
	err := serve(ctx, site, script, true, false, visible, nil, func(data []byte) error {
		record = data
		return nil
	})
	return record, err
}

func serve(ctx context.Context, site, script string, check, capture, visible bool, ready func(string) error, accept func([]byte) error) error {
	root, err := os.OpenRoot(site)
	if err != nil {
		return err
	}
	defer root.Close()
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer listener.Close()
	host := listener.Addr().String()
	var reports chan browserReport
	if check {
		reports = make(chan browserReport, 1)
	}
	var measured *atomic.Int64
	if visible {
		measured = new(atomic.Int64)
	}
	handler, err := siteHandler(root, host, script, reports, capture, measured)
	if err != nil {
		return err
	}
	server := http.Server{Handler: handler, ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 30 * time.Second, IdleTimeout: 30 * time.Second}
	stopped := make(chan error, 1)
	go func() { stopped <- server.Serve(listener) }()
	defer server.Close()
	url := "http://" + host + "/"
	if !check {
		if err := ready(url); err != nil {
			return err
		}
		select {
		case <-ctx.Done():
			return nil
		case err := <-stopped:
			return err
		}
	}
	return launchBrowser(ctx, url, measured, reports, stopped, accept)
}

func launchBrowser(ctx context.Context, url string, measured *atomic.Int64, reports <-chan browserReport, stopped <-chan error, accept func([]byte) error, extra ...string) error {
	browser := ""
	for _, name := range []string{"google-chrome", "chromium", "chromium-browser"} {
		if path, err := exec.LookPath(name); err == nil {
			browser = path
			break
		}
	}
	if browser == "" {
		return fmt.Errorf("install Chrome or Chromium with hardware WebGPU for --check")
	}
	// Chromium creates a Unix socket under TMPDIR. Deep build directories
	// can exceed the kernel's socket path limit before the page loads.
	profile, err := os.MkdirTemp("/tmp", "bitmeadow-browser-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(profile)
	ctx, cancel := context.WithTimeout(ctx, 60*time.Second)
	defer cancel()
	args := []string{"--no-first-run", "--no-default-browser-check",
		"--disable-background-networking", "--user-data-dir=" + profile}
	args = append(args, extra...)
	if measured != nil {
		// Leave compositing and WebGPU backend selection to Chrome.
		args = append(args, "--ozone-platform=wayland", "--window-size=440,260", "--app="+url)
	} else {
		args = append(args, "--headless", "--enable-gpu", "--use-angle=vulkan", "--enable-features=Vulkan",
			"--disable-vulkan-surface", "--enable-unsafe-webgpu", url)
	}
	cmd := exec.CommandContext(ctx, browser, args...)
	cmd.Env = append(os.Environ(), "TMPDIR=/tmp")
	// Give Chrome a chance to reap children and finish writing the temporary
	// profile before removing it, even after a failed probe.
	cmd.Cancel = func() error { return cmd.Process.Signal(syscall.SIGTERM) }
	cmd.WaitDelay = 5 * time.Second
	cmd.Stderr = os.Stderr
	if err := cmd.Start(); err != nil {
		return err
	}
	if measured != nil {
		measured.Store(int64(cmd.Process.Pid))
	}
	done := make(chan struct{})
	var waitErr error
	go func() { waitErr = cmd.Wait(); close(done) }()
	defer func() { cancel(); <-done }()
	select {
	case err := <-stopped:
		return err
	case <-ctx.Done():
		return fmt.Errorf("waiting for first Web frame: %w", ctx.Err())
	case <-done:
		if waitErr != nil {
			return fmt.Errorf("Chromium exited before presenting a Web frame: %w", waitErr)
		}
		return errors.New("Chromium exited before presenting a Web frame")
	case result := <-reports:
		if result.err != nil {
			return result.err
		}
		return accept(result.data)
	}
}
