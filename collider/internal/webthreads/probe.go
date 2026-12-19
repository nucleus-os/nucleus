// Package webthreads checks the experimental shared-memory ABI in Chromium.
package webthreads

import (
	"context"
	"path/filepath"

	"github.com/nucleus-os/nucleus/collider/internal/chromium"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/webcompiler"
	"github.com/nucleus-os/nucleus/collider/internal/webframework"
	"github.com/nucleus-os/nucleus/collider/internal/websdk"
	"github.com/nucleus-os/nucleus/collider/internal/webtools"
)

const (
	Control = "web.threads.control"
	Swift   = "web.threads.swift"
	fixture = "platforms/web/qualification/threads/"
)

var runner = linuxroot.Environment{Layers: []string{linuxroot.Runtime, linuxroot.Node, linuxroot.Browser}}

func Probe(name string) task.Task {
	var needs []string
	files := []string{fixture + "probe.cpp", fixture + "run.mjs"}
	if name == Swift {
		needs = []string{webcompiler.Name, websdk.Threaded}
		files = append(files, fixture+"Probe.swift")
	}
	return runner.Reads(webtools.Reads(task.Task{
		Name: name, Role: role.Linux, Target: "wasm32-unknown-emscripten", Configuration: "release",
		Recipe: identity.Module + "/internal/webthreads", Needs: needs, Outputs: []string{"record"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			in, err := webframework.Inputs(ctx, env, needs, files)
			in.Arguments = append(in.Arguments, name, chromium.Version, chromium.Digest)
			return in, err
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			w, err := webtools.Open(ctx, env, dir, name)
			if err != nil {
				return nil, err
			}
			link := []string{
				"-std=c++20", "-O2", "-pthread", "-fwasm-exceptions", "-sPTHREAD_POOL_SIZE=3",
				"-sALLOW_MEMORY_GROWTH", "-sMAXIMUM_MEMORY=2147483648", "-sALLOW_BLOCKING_ON_MAIN_THREAD=0",
				"-sENVIRONMENT=web,worker", "-sMODULARIZE", "-sEXPORT_ES6", "-sEXPORTED_RUNTIME_METHODS=HEAPU8",
				"--no-entry", "/repo/" + fixture + "probe.cpp", "-o", "probe.mjs",
			}
			if name == Swift {
				if err = w.Mount(webcompiler.Name, webcompiler.Mount); err != nil {
					return nil, err
				}
				if err = w.Mount(websdk.Threaded, "/sdk"); err != nil {
					return nil, err
				}
				flags := append(webframework.Flags("/sdk"), "-Xcc", "-pthread", "-Xcc", "-matomics", "-Xcc", "-mbulk-memory", "/repo/"+fixture+"Probe.swift", "-o", "Probe.o")
				if err = w.Run(task.Compile, "/work", webframework.Compiler, flags...); err != nil {
					return nil, err
				}
				link = append(link, "-DPROBE_SWIFT", "-Wl,--export=countVisits", "Probe.o", "/sdk/emscripten/wasm32/swiftrt.o", "-L/sdk/emscripten",
					"-lswiftSynchronization", "-lswiftCore", "-lswift_Concurrency", "-lswiftEmscriptenLibc", "-lswift_StringProcessing", "-lswift_RegexParser", "-lswiftCommandLineSupport")
			}
			if err = w.Run(task.Link, "/work", "/work/install/emscripten/em++", link...); err != nil {
				return nil, err
			}
			return execute(ctx, env, name, dir)
		}}))
}

func execute(ctx context.Context, env *task.Env, name, dir string) (map[string]string, error) {
	if err := chromium.Stage(ctx, dir); err != nil {
		return nil, err
	}
	root, err := runner.Root(ctx, env)
	if err != nil {
		return nil, err
	}
	// Chromium cannot nest its sandbox here. Give the isolated run only
	// its own workspace and driver, with loopback inside the namespace.
	cmd := process.Command{
		Path: webtools.Node, Args: []string{"/run.mjs", name, chromium.Version}, Dir: "/work", Isolated: true,
		Env: []string{"PATH=/usr/bin", "HOME=/tmp", "LANG=C.UTF-8"},
		Root: root.With(
			process.Bind{Source: dir, Target: "/work", Writable: true},
			process.Bind{Source: filepath.Join(env.Workspace, fixture+"run.mjs"), Target: "/run.mjs"}),
	}
	if err = env.Execute(ctx, []task.Action{{Name: name + ".browser", Class: task.Test, Command: cmd}}); err != nil {
		return nil, err
	}
	return map[string]string{"record": filepath.Join(dir, "record.json")}, nil
}
