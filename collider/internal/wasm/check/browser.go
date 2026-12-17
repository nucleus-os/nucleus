package check

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/base64"
	"fmt"
	"os"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const (
	chromium      = "159.0.8154.59"
	browserDigest = "175781202ddace36fc99c5f7ea3d610bb43a6e0bebe318ac61fd4480b0d3f693"
	loader        = "platforms/web/qualification/browser/consumer.js"
	appLoader     = "platforms/web/qualification/browser/application.js"
	bridgeLoader  = "platforms/web/qualification/browser/bridge.js"
)

func prepareBrowser(ctx context.Context, env *task.Env, dir string, wasm, bindings []byte, driver string) (process.Command, error) {
	const source = "https://storage.googleapis.com/chrome-for-testing-public/" + chromium + "/linux64/chrome-headless-shell-linux64.zip"
	root := env.Workspace
	sandbox, err := linuxroot.BrowserRun.Root(ctx, env)
	if err != nil {
		return process.Command{}, err
	}
	download, err := acquire.Fetch(ctx, source, browserDigest)
	if err != nil {
		return process.Command{}, err
	}
	defer download.Release()
	reader, err := zip.OpenReader(download.Path)
	if err != nil {
		return process.Command{}, err
	}
	defer reader.Close()
	if err := os.CopyFS(dir, reader); err != nil {
		return process.Command{}, err
	}
	js, err := os.ReadFile(filepath.Join(root, loader))
	if err != nil {
		return process.Command{}, err
	}
	if len(bindings) != 0 {
		for _, script := range []string{driver, bridgeLoader} {
			host, err := os.ReadFile(filepath.Join(root, script))
			if err != nil {
				return process.Command{}, err
			}
			js = append(append(host, '\n'), js...)
		}
	}
	// A self-contained page needs neither a server nor file access from JS.
	page := filepath.Join(dir, "consumer.html")
	document := "<!doctype html><meta charset=utf-8><body><script>const binary='" + base64.StdEncoding.EncodeToString(wasm) +
		"', bindings='" + base64.StdEncoding.EncodeToString(bindings) + "';\n" + string(js) + "</script>"
	if err := os.WriteFile(page, []byte(document), 0600); err != nil {
		return process.Command{}, err
	}
	budget := "60000"
	if len(bindings) != 0 {
		// Leave room for off-thread compilation and the first compositor
		// callback. Once the fixture settles, virtual time skips to the end.
		budget = "300000"
	}
	// Chromium cannot create nested user namespaces on the Linux role.
	// Run only the pinned shell and generated page inside a fresh offline
	// root of the browser's own trees, with no checkout, host profile,
	// desktop or writable host mount.
	return process.Command{
		Path: "/browser/chrome-headless-shell",
		Args: []string{"--no-sandbox", "--dump-dom", "--virtual-time-budget=" + budget, "--disable-gpu",
			"--user-data-dir=/tmp/profile", "file:///consumer.html"},
		Env: []string{"HOME=/tmp", "PATH=/usr/bin", "LANG=C.UTF-8"}, Dir: "/tmp", Isolated: true,
		Root: sandbox.With(
			process.Bind{Source: filepath.Join(dir, "chrome-headless-shell-linux64"), Target: "/browser"},
			process.Bind{Source: page, Target: "/consumer.html"},
		),
	}, nil
}

func browserResult(dom []byte) ([]byte, error) {
	_, result, ok := bytes.Cut(dom, []byte("<body>passed:"))
	value, rest, closed := bytes.Cut(result, []byte("</body>"))
	if !ok || !closed || bytes.Contains(rest, []byte("<body>")) {
		return nil, fmt.Errorf("missing completed browser consumer, see browser log")
	}
	return base64.StdEncoding.DecodeString(string(value))
}
