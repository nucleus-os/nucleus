package webapp

import (
	"context"
	"io"
	"os"
	"path/filepath"
	"slices"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/nucleusrun"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/webcompiler"
	"github.com/nucleus-os/nucleus/collider/internal/webframework"
	"github.com/nucleus-os/nucleus/collider/internal/webkitbindings"
	"github.com/nucleus-os/nucleus/collider/internal/webport"
	"github.com/nucleus-os/nucleus/collider/internal/webrender"
	"github.com/nucleus-os/nucleus/collider/internal/websdk"
	"github.com/nucleus-os/nucleus/collider/internal/webskia"
	"github.com/nucleus-os/nucleus/collider/internal/webtools"
)

const (
	WorkerClient = "web.threads.client"
	WorkerCheck  = "web.threads.application"
	Progress     = "web.threads.progress"
	Measure      = "web.threads.measure"
	fixture      = "platforms/web/qualification/threads/"
	scene        = "integration-tests/gpu-view/Sources/GPUViewScenes/"
)

// WorkerTasks keeps the hardware check and its application outside the SDK
// archive. Editing the document or worker script reuses the linked client.
func WorkerTasks(m webframework.Modules) []task.Task {
	a := application{m}
	mounts := map[string]string{
		webcompiler.Name: webcompiler.Mount, websdk.Threaded: "/sdk", webskia.Threaded: "/skia",
		webport.Name: "/port", webframework.Threaded: "/frameworks", webrender.Threaded: "/render",
		webframework.WorkerHost: "/host", webkitbindings.Threaded: "/kit",
	}
	var needs []string
	for name := range mounts {
		needs = append(needs, name)
	}
	slices.Sort(needs)
	client := []string{fixture + "Client.swift", scene + "FillRenderer.swift", scene + "GPUViewShaderModules.swift",
		"integration-tests/gpu-view/Support/GPUViewTestSupport/InteractionPanel.swift"}
	files := append(a.sources(), assembly+"WorkerRenderer.swift", fixture+"graphics.cpp", fixture+"imports.js", fixture+"allocations.cpp",
		webrender.Bridge(m)+"/include", webrender.Bridge(m)+"/DrawingPriv.hpp", webrender.TextBridge(m)+"/include",
		rendering+"GraphiteDevice.cpp", rendering+"GraphiteDevice.hpp", rendering+"WebGraphite.cpp", rendering+"WebGraphite.hpp")
	files = append(files, m.Headers()...)
	files = append(files, client...)
	build := fonts.Reads(webtools.Reads(task.Task{
		Name: WorkerClient, Role: role.Linux, Target: "wasm32-unknown-emscripten", Configuration: "release",
		Recipe: identity.Module + "/internal/webapp", Needs: needs, Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			in, err := webframework.Inputs(ctx, env, needs, files)
			in.Arguments = append(in.Arguments, a.objects()...)
			in.Arguments = append(in.Arguments, a.gpuObjects()...)
			return in, err
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			w, err := webtools.Open(ctx, env, dir, WorkerClient)
			if err != nil {
				return nil, err
			}
			defer w.Close()
			for _, name := range needs {
				if err := w.Mount(name, mounts[name]); err != nil {
					return nil, err
				}
			}
			sdk, err := env.Tree(ctx, websdk.Threaded)
			if err != nil {
				return nil, err
			}
			if err := webrender.HeaderView(dir, sdk); err != nil {
				return nil, err
			}
			if err := a.compile(ctx, env, w, webrender.Threaded); err != nil {
				return nil, err
			}
			args := append(a.externalFlags(), webframework.PthreadFlags()...)
			for _, path := range client {
				args = append(args, "/repo/"+path)
			}
			if err := w.Run(task.Compile, "/work", webframework.Compiler, append(args, "-module-name", "WorkerClient", "-o", "Client.o")...); err != nil {
				return nil, err
			}
			glyphs, err := env.Environment(ctx, linuxroot.Fonts)
			if err != nil {
				return nil, err
			}
			if err := stage(filepath.Join(glyphs, font), dir+"/fallback.ttf"); err != nil {
				return nil, err
			}
			kit, err := env.Tree(ctx, webkitbindings.Threaded)
			if err != nil {
				return nil, err
			}
			if err := stage(kit+"/runtime.mjs", dir+"/site/runtime.js"); err != nil {
				return nil, err
			}
			link := append(a.link("web,worker", "/work/fallback.ttf", "site/app.js"), a.gpuObjects()...)
			// Pthreads import memory. JavaScriptKit needs the same memory
			// exported from the instance so it can refresh views after growth.
			link = append(link, "-pthread", "-g2", "-Wl,--export-memory", "-sPTHREAD_POOL_SIZE=1", "-sALLOW_BLOCKING_ON_MAIN_THREAD=0",
				"-sDYNAMIC_EXECUTION=0", "--pre-js", "/repo/"+fixture+"imports.js", "/repo/"+fixture+"graphics.cpp",
				"/repo/"+fixture+"allocations.cpp", "-Wl,--wrap=malloc,--wrap=calloc,--wrap=realloc",
				"-Wl,--export=motionInput", "-Wl,--export=motionCompletions",
				"-Wl,--export=openRenderer", "-Wl,--export=drawRevision", "-Wl,--export=closeRenderer",
				"-Wl,--export=submittedUIFrame", "-Wl,--export=completeUIFrame")
			if err := w.Run(task.Link, "/work", webrender.Em, link...); err != nil {
				return nil, err
			}
			tree := dir + "/site.tar"
			return map[string]string{"tree": tree}, archive.Write(dir+"/site", tree)
		},
	}))
	return []task.Task{build, workerProbe(build, WorkerCheck), workerProbe(build, Progress), workerProbe(build, Measure)}
}

func workerProbe(build task.Task, name string) task.Task {
	const runtime = "platforms/web/Runtime/"
	scripts := []string{fixture + "client.js", fixture + "index.html",
		runtime + "canvas.js", runtime + "graphite.js", runtime + "worker-surface.js", runtime + "worker-frames.js",
		runtime + "application.js", runtime + "document.js", runtime + "services.js"}
	const report = "globalThis.reportURL = document.currentScript.dataset.report"
	script, worker := report, "application-worker.js"
	hardware := "Chrome or Chromium with hardware WebGPU"
	if name != WorkerCheck {
		script += "; globalThis.progress = true"
		worker = "progress-worker.js"
		scripts = append(scripts, fixture+"progress.js")
	}
	if name == Measure {
		hardware += " and an active physical Wayland display"
		script += "; globalThis.measure = true"
	}
	scripts = append(scripts, fixture+worker)
	return task.Task{
		Name: name, Role: role.Linux, Target: build.Target, Configuration: "release",
		Recipe: build.Recipe, Needs: []string{WorkerClient}, Outputs: []string{"record"},
		Hardware: hardware, Measures: name == Measure,
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			in, err := webframework.Inputs(ctx, env, []string{WorkerClient}, scripts)
			in.Arguments = append(in.Arguments, script)
			return in, err
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			site := dir + "/site"
			root, err := env.Tree(ctx, WorkerClient)
			if err != nil {
				return nil, err
			}
			if err := os.CopyFS(site, os.DirFS(root)); err != nil {
				return nil, err
			}
			for _, file := range scripts {
				name := filepath.Base(file)
				if name == worker {
					name = "worker.js"
				}
				if err := stage(filepath.Join(env.Workspace, file), filepath.Join(site, name)); err != nil {
					return nil, err
				}
			}
			probe := nucleusrun.Probe
			if name == Measure {
				probe = nucleusrun.MeasureWeb
			}
			var data []byte
			err = env.Execute(ctx, []task.Action{{
				Name: name + ".browser", Class: task.Test,
				Func: func(ctx context.Context, log io.Writer) error {
					var err error
					data, err = probe(ctx, site, script)
					return err
				},
			}})
			if err != nil {
				return nil, err
			}
			record := dir + "/application.json"
			return map[string]string{"record": record}, os.WriteFile(record, data, 0644)
		},
	}
}
