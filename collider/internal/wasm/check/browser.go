package check

import (
	"context"
	"encoding/base64"
	"os"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/headless"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const (
	loader       = "platforms/web/qualification/browser/consumer.js"
	appLoader    = "platforms/web/qualification/browser/application.js"
	bridgeLoader = "platforms/web/qualification/browser/bridge.js"
)

func prepareBrowser(ctx context.Context, env *task.Env, dir string, wasm, bindings []byte, driver string) (process.Command, error) {
	root := env.Workspace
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
	document := "<!doctype html><meta charset=utf-8><body><script>const binary='" + base64.StdEncoding.EncodeToString(wasm) +
		"', bindings='" + base64.StdEncoding.EncodeToString(bindings) + "';\n" + string(js) + "</script>"
	budget := "60000"
	if len(bindings) != 0 {
		// Leave room for off-thread compilation and the first compositor
		// callback. Once the fixture settles, virtual time skips to the end.
		budget = "300000"
	}
	return headless.Page(ctx, env, dir, document, budget)
}
