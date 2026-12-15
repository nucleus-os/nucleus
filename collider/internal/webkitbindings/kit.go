// Package webkitbindings builds the JavaScriptKit runtime and executor
// against the full Swift Emscripten SDK.
package webkitbindings

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/wasm/bindings"
	"github.com/nucleus-os/nucleus/collider/internal/websdk"
)

const Name = "web.javascriptkit"

func Task() task.Task {
	return task.Task{Name: Name, Role: role.Linux, Target: "wasm32-unknown-emscripten", Configuration: "release",
		Recipe: identity.Module + "/internal/webkitbindings", Needs: []string{websdk.Name}, Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			digest, err := env.Digest(websdk.Name, "tree")
			return identity.Inputs{Arguments: []string{websdk.Swift.SHA256, websdk.Emscripten.SHA256, bindings.KitRevision, bindings.KitDigest},
				Consumed: map[string]string{websdk.Name + ":tree": digest}}, err
		}, Run: build}
}

func build(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
	sdk, err := env.Tree(ctx, websdk.Name)
	if err != nil {
		return nil, err
	}
	kit, err := acquire.Fetch(ctx, "https://codeload.github.com/swiftwasm/JavaScriptKit/tar.gz/"+bindings.KitRevision, bindings.KitDigest)
	if err != nil {
		return nil, err
	}
	defer kit.Release()
	const prefix = "JavaScriptKit-" + bindings.KitRevision + "/"
	const runtime = "Plugins/PackageToJS/Templates/runtime.mjs"
	out := filepath.Join(dir, "bindings")
	if err := os.Mkdir(out, 0755); err != nil {
		return nil, err
	}
	var steps []task.Action
	unpack := func(name, path string, args ...string) {
		steps = append(steps, task.Action{Name: Name + "." + name, Class: task.Acquire, Command: process.Command{
			Path: "/usr/bin/tar", Args: append([]string{"-xf", path}, args...), Dir: dir, Isolated: true}})
	}
	unpack("sources", kit.Path, "--strip-components=1", prefix+"Sources", prefix+runtime)
	for i, input := range []websdk.Input{websdk.Swift, websdk.Emscripten} {
		file, release, err := input.Open(ctx, env.Workspace)
		if err != nil {
			return nil, err
		}
		defer release()
		unpack(fmt.Sprintf("compiler%d", i), file)
	}
	if err := env.Execute(ctx, steps); err != nil {
		return nil, err
	}
	if err := os.Rename(filepath.Join(dir, runtime), filepath.Join(out, "runtime.mjs")); err != nil {
		return nil, err
	}
	if err := imports(dir, out); err != nil {
		return nil, err
	}
	const sys = "/work/install/emscripten/cache/sysroot"
	flags := []string{"-target", "wasm32-unknown-emscripten", "-resource-dir", "/sdk", "-sdk", sys,
		"-Xfrontend", "-internalize-at-link", "-swift-version", "6", "-parse-as-library", "-package-name", "Nucleus",
		"-whole-module-optimization", "-O", "-I", "bindings", "-module-alias", "WasmLibc=EmscriptenLibc",
		"-emit-object", "-avoid-emit-module-source-info"}
	for _, name := range []string{"JavaScriptKit", "JavaScriptEventLoop"} {
		c := "_C" + name
		src := "Sources/" + c
		include := "bindings/" + c
		if err := os.Rename(filepath.Join(dir, src, "include"), filepath.Join(dir, include)); err != nil {
			return nil, err
		}
		input := src + "/" + c + ".c"
		if name == "JavaScriptKit" {
			// Upstream guards the full-Swift callbacks with __wasi__.
			code, err := os.ReadFile(filepath.Join(dir, input))
			if err != nil {
				return nil, err
			}
			const gate = "# if defined(__wasi__) && !defined(__EMBEDDED_SWIFT__)"
			if strings.Count(string(code), gate) != 1 {
				return nil, fmt.Errorf("review JavaScriptKit callback gate")
			}
			text := strings.Replace(string(code), gate, "# if defined(__EMSCRIPTEN__) && !defined(__EMBEDDED_SWIFT__)\n#include <stdbool.h>", 1)
			input = c + ".c"
			if err := os.WriteFile(filepath.Join(dir, input), []byte(text), 0644); err != nil {
				return nil, err
			}
		}
		if err := compile(ctx, env, dir, sdk, c, "/work/install/bin/clang", "--target=wasm32-unknown-emscripten", "--sysroot="+sys,
			"-O2", "-I", include, "-c", input, "-o", "bindings/"+c+".o"); err != nil {
			return nil, err
		}
		flags = append(flags, "-I", include)
		args := append(flags, "-module-name", name, "-emit-module", "-emit-module-path", "bindings/"+name+".swiftmodule", "-o", "bindings/"+name+".o")
		if name == "JavaScriptKit" {
			args = append(args, "-enable-experimental-feature", "Extern")
		}
		err := filepath.WalkDir(dir+"/Sources/"+name, func(path string, e os.DirEntry, err error) error {
			if err != nil {
				return err
			}
			if e.IsDir() && strings.HasSuffix(path, ".docc") {
				return filepath.SkipDir
			}
			// Only the single-threaded executor is supported by this SDK.
			if name == "JavaScriptEventLoop" && (strings.HasPrefix(e.Name(), "WebWorker") || e.Name() == "JSRemote.swift" || e.Name() == "JSSending.swift") {
				return nil
			}
			if strings.HasSuffix(path, ".swift") && e.Name() != "Macros.swift" {
				args = append(args, strings.TrimPrefix(path, dir+"/"))
			}
			return nil
		})
		if err != nil {
			return nil, err
		}
		if err := compile(ctx, env, dir, sdk, name, "/work/"+websdk.Compiler+"/usr/bin/swiftc", args...); err != nil {
			return nil, err
		}
	}
	tree := filepath.Join(dir, "bindings.tar")
	return map[string]string{"tree": tree}, archive.Write(out, tree)
}

func compile(ctx context.Context, env *task.Env, dir, sdk, name, compiler string, args ...string) error {
	sandbox := []string{"--unshare-all", "--die-with-parent", "--ro-bind", "/usr", "/usr", "--symlink", "usr/bin", "/bin", "--symlink", "usr/lib", "/lib", "--symlink", "usr/lib64", "/lib64", "--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp", "--bind", dir, "/work", "--ro-bind", sdk, "/sdk", "--chdir", "/work", compiler}
	return env.Execute(ctx, []task.Action{{Name: Name + "." + name, Class: task.Compile, Command: process.Command{
		Path: "/usr/bin/bwrap", Args: append(sandbox, args...), Env: []string{"HOME=/tmp", "PATH=/usr/bin:/bin", "LC_ALL=C"}}}})
}

func imports(dir, out string) error {
	// emcc resolves by field name even for imports outside env. Declare
	// only the two explicit upstream namespaces. The instance receives
	// those imports directly and must never call an env substitute.
	var library strings.Builder
	library.WriteString("addToLibrary({\n")
	for _, source := range []struct{ path, pattern string }{
		{"_CJavaScriptKit/include/_CJavaScriptKit.h", `IMPORT_JS_FUNCTION\((swjs_\w+),`},
		{"JavaScriptKit/BridgeJSIntrinsics.swift", `module: "bjs", name: "(swift_js_\w+)"`},
	} {
		input, err := os.ReadFile(dir + "/Sources/" + source.path)
		if err != nil {
			return err
		}
		for _, m := range regexp.MustCompile(source.pattern).FindAllStringSubmatch(string(input), -1) {
			library.WriteString(m[1] + ": function() { throw Error('unexpected env import " + m[1] + "') },\n")
		}
	}
	library.WriteString("})\n")
	return os.WriteFile(out+"/imports.js", []byte(library.String()), 0644)
}
