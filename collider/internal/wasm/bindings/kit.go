// Package bindings builds the application fixture's browser-only runtime.
package bindings

import (
	"context"
	"os"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/wasm"
)

// JavaScriptKit 0.64.0. Compile the dynamic API and executor only. No
// BridgeJS macro invocation, host plugin or SwiftSyntax in this fixture.
const KitRevision = "0628da70ac182ec34adfa8731195c9c5a82ef83a"
const KitDigest = "6a12bc7c165a507037ed29014002d526609c42e94035472e6680822cab4ffd02"

func Task() task.Task {
	return task.Task{
		Name: wasm.Bindings, Role: role.Linux, Group: "tests", Target: wasm.Target, Configuration: "release",
		Tools: []string{"swift"}, Outputs: []string{"tree", "runtime"}, Recipe: identity.Module + "/internal/wasm/bindings",
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			p, err := wasm.ReadPins(env.Workspace)
			return identity.Inputs{Arguments: []string{wasm.Target, p.Snapshot, p.WasmSDK.SHA256, KitRevision, KitDigest}}, err
		},
		Run: build,
	}
}

func build(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
	sdk, err := wasm.OpenSDK(ctx, env, dir, "JavaScriptKit")
	if err != nil {
		return nil, err
	}
	defer sdk.Release()
	tree := filepath.Join(dir, "bindings")
	if err := os.Mkdir(tree, 0755); err != nil {
		return nil, err
	}
	kit, err := acquire.Fetch(ctx, "https://codeload.github.com/swiftwasm/JavaScriptKit/tar.gz/"+KitRevision, KitDigest)
	if err != nil {
		return nil, err
	}
	defer kit.Release()
	unpack := func(name, path string, extra ...string) task.Action {
		return task.Action{Name: wasm.Bindings + "." + name, Class: task.Acquire,
			Command: process.Command{Path: "/usr/bin/tar", Args: append([]string{"-xzf", path}, extra...), Dir: dir, Isolated: true}}
	}
	// Sources/JavaScriptKit/Runtime/index.mjs is a symlink to this template.
	const runtime = "Plugins/PackageToJS/Templates/runtime.mjs"
	const prefix = "JavaScriptKit-" + KitRevision + "/"
	if err := env.Execute(ctx, []task.Action{
		unpack("sdk", sdk.Archive),
		unpack("bindings", kit.Path, "--strip-components=1", prefix+"Sources", prefix+runtime),
	}); err != nil {
		return nil, err
	}
	src := filepath.Join(dir, "Sources")
	var actions []task.Action
	var includes []string
	modules := []string{"JavaScriptKit", "JavaScriptEventLoop"}
	for _, name := range modules {
		c := "_C" + name
		inc := filepath.Join(tree, c)
		if err := os.CopyFS(inc, os.DirFS(filepath.Join(src, c, "include"))); err != nil {
			return nil, err
		}
		includes = append(includes, "-I", inc)
		obj := filepath.Join(tree, c+".o")
		cmd := sdk.Swift()
		cmd.Path = filepath.Join(sdk.Bin, "clang")
		cmd.Args = []string{"-target", wasm.Target, "--sysroot=" + filepath.Join(sdk.Root, "WASI.sdk"), "-O2",
			"-I", inc, "-c", filepath.Join(src, c, c+".c"), "-o", obj}
		actions = append(actions, task.Action{Name: wasm.Bindings + "." + c, Class: task.Compile, Command: cmd})
	}
	for _, name := range modules {
		obj := filepath.Join(tree, name+".o")
		// Source-info sidecars contain the absolute extraction path.
		flags := []string{"-parse-as-library", "-module-name", name, "-I", tree, "-whole-module-optimization", "-avoid-emit-module-source-info",
			"-emit-module", "-emit-module-path", filepath.Join(tree, name+".swiftmodule"), "-emit-object", "-o", obj}
		if name == "JavaScriptKit" {
			flags = append(flags, "-enable-experimental-feature", "Extern")
		}
		flags = append(flags, includes...)
		err := filepath.WalkDir(filepath.Join(src, name), func(path string, entry os.DirEntry, err error) error {
			if err != nil {
				return err
			}
			if entry.IsDir() && strings.HasSuffix(path, ".docc") {
				return filepath.SkipDir
			}
			if strings.HasSuffix(path, ".swift") && entry.Name() != "Macros.swift" {
				flags = append(flags, path)
			}
			return nil
		})
		if err != nil {
			return nil, err
		}
		action := task.Action{Name: wasm.Bindings + "." + name, Class: task.Compile, Command: sdk.Swift(flags...)}
		if name == "JavaScriptEventLoop" {
			action.After = []string{wasm.Bindings + ".JavaScriptKit"}
		}
		actions = append(actions, action)
	}

	if err := env.Execute(ctx, actions); err != nil {
		return nil, err
	}
	out := filepath.Join(dir, "bindings.tar")
	return map[string]string{"tree": out, "runtime": filepath.Join(dir, runtime)}, archive.Write(tree, out)
}
