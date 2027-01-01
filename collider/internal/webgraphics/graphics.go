// Package webgraphics checks the worker graphics boundary before the UI
// joins the threaded runtime. Only explicit local runs need a hardware GPU.
package webgraphics

import (
	"context"
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowrun"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webframework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webport"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webrender"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/websdk"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webskia"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webtools"
)

const (
	Name      = "web.threads.graphics"
	fixture   = "platforms/web/qualification/threads/"
	rendering = "platforms/web/Sources/WebRendering/"
	runtime   = "platforms/web/Runtime/"
)

func Task(web webframework.Modules) task.Task {
	needs := []string{webport.Name, webskia.Name, websdk.Name}
	bridge := webrender.Bridge(web)
	scripts := []string{fixture + "graphics.js", fixture + "worker.js", runtime + "canvas.js", runtime + "graphite.js", runtime + "worker-surface.js"}
	paths := append([]string{rendering + "RenderThread.cpp", fixture + "transport.js", fixture + "blend.cpp",
		rendering + "GraphiteDevice.cpp", rendering + "GraphiteDevice.hpp",
		bridge + "/DrawingPriv.hpp", bridge + "/include/SkiaGraphite/Graphite.hpp"}, scripts...)
	return webtools.Reads(task.Task{
		Name: Name, Role: role.Linux, Target: "wasm32-unknown-emscripten", Configuration: "release",
		Recipe: identity.Module + "/internal/webgraphics", Needs: needs, Outputs: []string{"record"},
		Hardware: "Chrome or Chromium with hardware WebGPU",
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			return webframework.Inputs(ctx, env, needs, paths)
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			site := filepath.Join(dir, "site")
			if err := os.Mkdir(site, 0755); err != nil {
				return nil, err
			}
			if err := link(ctx, env, dir, "/repo/"+bridge); err != nil {
				return nil, err
			}
			for _, path := range scripts {
				data, err := os.ReadFile(filepath.Join(env.Workspace, path))
				if err != nil {
					return nil, err
				}
				if err := os.WriteFile(filepath.Join(site, filepath.Base(path)), data, 0644); err != nil {
					return nil, err
				}
			}
			const page = `<!doctype html><canvas></canvas><script type="module" src="/graphics.js"></script>`
			if err := os.WriteFile(filepath.Join(site, "index.html"), []byte(page), 0644); err != nil {
				return nil, err
			}
			data, err := bitmeadowrun.Probe(ctx, site, "globalThis.reportURL = document.currentScript.dataset.report")
			if err != nil {
				return nil, err
			}
			record := filepath.Join(dir, "graphics.json")
			return map[string]string{"record": record}, os.WriteFile(record, data, 0644)
		},
	})
}

func link(ctx context.Context, env *task.Env, dir, bridge string) error {
	w, err := webtools.Open(ctx, env, dir, Name)
	if err != nil {
		return err
	}
	defer w.Close()
	if err := w.Mount(webskia.Name, "/skia"); err != nil {
		return err
	}
	if err := w.Mount(webport.Name, "/port"); err != nil {
		return err
	}
	// Only the Swift annotations in the public drawing header are needed.
	if err := w.Mount(websdk.Name, "/sdk"); err != nil {
		return err
	}
	if err := os.Symlink("/sdk/clang/include/swift", filepath.Join(dir, "swift")); err != nil {
		return err
	}
	const render = "/repo/" + rendering
	flags := append(webrender.GraphiteFlags(render), "-I/work", "-I"+bridge, "-I"+bridge+"/include",
		"-pthread", "-g2", "-sPTHREAD_POOL_SIZE=1", "-sALLOW_BLOCKING_ON_MAIN_THREAD=0",
		"-sENVIRONMENT=web,worker", "-sDYNAMIC_EXECUTION=0", "--pre-js", "/repo/"+fixture+"transport.js",
		"/repo/"+rendering+"RenderThread.cpp", "/repo/"+fixture+"blend.cpp", "-o", "site/draw.js")
	return w.Run(task.Link, "/work", webrender.Em, flags...)
}
