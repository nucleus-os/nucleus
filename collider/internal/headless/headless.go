// Package headless runs self-contained qualification pages in pinned Chromium.
package headless

import (
	"bytes"
	"context"
	"encoding/base64"
	"fmt"
	"os"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/chromium"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// Page prepares an offline Linux command. Acquire the browser on the host.
func Page(ctx context.Context, env *task.Env, dir, document, budget string) (process.Command, error) {
	sandbox, err := linuxroot.BrowserRun.Root(ctx, env)
	if err != nil {
		return process.Command{}, err
	}
	if err := chromium.Stage(ctx, dir); err != nil {
		return process.Command{}, err
	}
	page := filepath.Join(dir, "consumer.html")
	if err := os.WriteFile(page, []byte(document), 0600); err != nil {
		return process.Command{}, err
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

// Result extracts the single base64 payload published by a successful page.
func Result(dom []byte) ([]byte, error) {
	_, result, ok := bytes.Cut(dom, []byte("<body>passed:"))
	value, rest, closed := bytes.Cut(result, []byte("</body>"))
	if !ok || !closed || bytes.Contains(rest, []byte("<body>")) {
		return nil, fmt.Errorf("missing completed browser page, see browser log")
	}
	return base64.StdEncoding.DecodeString(string(value))
}
