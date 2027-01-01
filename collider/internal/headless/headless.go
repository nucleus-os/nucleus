// Package headless runs self-contained qualification pages in pinned Chromium.
package headless

import (
	"bytes"
	"context"
	"encoding/base64"
	"fmt"
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/chromium"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// publish runs the page's work and leaves its base64 result as the page's
// whole body. The browser prints the page at its load event, which a frame
// left open holds back until the work settles. The work so takes the time
// it needs, such as a compiler's on other threads of a busy machine, and
// only the command's own deadline ends it. Chromium's virtual time does not
// wait for those threads: its budget can run out before they finish.
const publish = `async function publish(work) {
    const loading = document.documentElement.appendChild(document.createElement("iframe"))
    loading.contentDocument.open()
    document.body.replaceChildren()
    try {
        document.body.textContent = "passed:" + await work()
    } catch (error) {
        document.body.textContent = "failed:" + error
    }
    loading.contentDocument.close()
    loading.remove()
}
`

// Page prepares an offline Linux command for a page with this head, whose
// script passes publish a function that returns its base64 result. The
// command ends once the function settles, so run it under a deadline.
// Acquire the browser on the host.
func Page(ctx context.Context, env *task.Env, dir, head, script string) (process.Command, error) {
	document := "<!doctype html><meta charset=utf-8>" + head + "<body><script>" + publish + script + "</script>"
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
		Args: []string{"--no-sandbox", "--dump-dom", "--disable-gpu",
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
