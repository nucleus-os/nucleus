package check

import (
	"context"
	"encoding/base64"
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/headless"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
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
	script := "const binary='" + base64.StdEncoding.EncodeToString(wasm) +
		"', bindings='" + base64.StdEncoding.EncodeToString(bindings) + "';\n" + string(js)
	return headless.Page(ctx, env, dir, "", script)
}
