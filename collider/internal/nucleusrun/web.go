package nucleusrun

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
	"syscall"
	"time"
)

type browserReport struct {
	png []byte
	err error
}

func siteHandler(root *os.Root, host, script string, reports chan<- browserReport, capture bool) (http.Handler, error) {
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
		w.Header().Set("Cross-Origin-Resource-Policy", "same-origin")
		w.Header().Set("Cache-Control", "no-store")
		if reports != nil && r.URL.Path == endpoint && r.Method == "POST" && r.Header.Get("Origin") == "http://"+host {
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
		switch r.URL.Path {
		case "/", "/index.html":
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			w.Header().Set("Cache-Control", "no-cache")
			w.Header().Set("X-Frame-Options", "DENY")
			w.Write(index)
			return
		case "/check.js":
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
	return serve(ctx, site, checkScript, check, capture, ready)
}

// CheckWebInSoftware checks a private build's first frame as Web does, on a
// machine that may have no GPU. Chromium then draws WebGPU in software and
// says so, and the SDK refuses such an adapter because an application would
// run too slowly on it. Only this check hides that from the page. The setup
// script configures the fixture before its first frame.
func CheckWebInSoftware(ctx context.Context, site, capture, setup string) error {
	return serve(ctx, site, softwareScript+setup+"\n"+checkScript, true, capture, nil)
}

// ProbeInSoftware runs a private browser interaction check on a CPU-only runner.
func ProbeInSoftware(ctx context.Context, site, script string) error {
	return Probe(ctx, site, softwareScript+script)
}

// Probe runs a private build in a disposable headless Chromium profile with
// script loaded before it. The script posts text for a failure, or an empty
// octet stream, to the address in its element's data-report attribute.
func Probe(ctx context.Context, site, script string) error {
	return serve(ctx, site, script, true, "", nil)
}

func serve(ctx context.Context, site, script string, check bool, capture string, ready func(string) error) error {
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
	handler, err := siteHandler(root, host, script, reports, capture != "")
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
	profile, err := os.MkdirTemp("/tmp", "nucleus-browser-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(profile)
	ctx, cancel := context.WithTimeout(ctx, 60*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, browser, "--headless", "--no-first-run", "--no-default-browser-check",
		"--disable-background-networking", "--enable-gpu", "--use-angle=vulkan", "--enable-features=Vulkan",
		"--disable-vulkan-surface", "--enable-unsafe-webgpu", "--user-data-dir="+profile, url)
	cmd.Env = append(os.Environ(), "TMPDIR=/tmp")
	// Give Chrome a chance to reap children and finish writing the temporary
	// profile before removing it, even after a failed probe.
	cmd.Cancel = func() error { return cmd.Process.Signal(syscall.SIGTERM) }
	cmd.WaitDelay = 5 * time.Second
	cmd.Stderr = os.Stderr
	if err := cmd.Start(); err != nil {
		return err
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
		if capture != "" {
			return writeCapture(capture, func(w io.Writer) error {
				_, err := w.Write(result.png)
				return err
			})
		}
		return nil
	}
}
