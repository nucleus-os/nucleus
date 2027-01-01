package webapp

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/slang"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webcompiler"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webframework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webrender"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webruntime"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/websdk"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webskia"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/webtools"
)

const Distribution = "web.distribution"
const packageRoot = "platforms/web/Package"

// shaderHeaders are the headers applications include, in Shaders here too.
const shaderHeaders = "sdk/package/Shaders"

func distributionInputs() []string {
	files := []string{packageRoot, shaderHeaders, "LICENSE", "NOTICE"}
	for _, name := range strings.Fields("skia skcms freetype harfbuzz icu libpng zlib swift tracy") {
		files = append(files, "third-party/notices/"+name+".txt")
	}
	return files
}

// A client never receives package access to the frameworks.
func (a application) externalFlags() []string {
	flags := append(webframework.Flags("/sdk"), "-I", "/frameworks")
	flags = append(flags, webframework.KitImports()...)
	flags = append(flags, a.UIImports("/repo", "/frameworks")...)
	flags[slices.Index(flags, "-package-name")+1] = "ExternalApplication"
	return flags
}

func stage(from, to string) error {
	if err := os.MkdirAll(filepath.Dir(to), 0755); err != nil {
		return err
	}
	info, err := os.Stat(from)
	if err != nil {
		return err
	}
	if info.IsDir() {
		return os.CopyFS(to, os.DirFS(from))
	}
	data, err := os.ReadFile(from)
	if err != nil {
		return err
	}
	return os.WriteFile(to, data, 0644)
}

// Compile the host once and export offline link arguments without a Skia source tree.
func (a application) distribute(ctx context.Context, env *task.Env, w *webtools.Workspace, mounts map[string]string) error {
	out := w.Dir + "/out"
	var cpp, link []string
	args := []string{"-c"}
	for _, arg := range a.link(fallback, "out/app.mjs") {
		switch {
		case strings.HasSuffix(arg, ".cpp"):
			cpp = append(cpp, arg)
			link = append(link, "/objects/"+strings.TrimSuffix(filepath.Base(arg), ".cpp")+".o")
		case strings.HasPrefix(arg, "-I"), strings.HasPrefix(arg, "-D"), arg == "-std=c++20", arg == "-fno-rtti":
			args = append(args, arg)
		case strings.HasPrefix(arg, "--use-port="), arg == "-O2", arg == "-fwasm-exceptions", arg == "-pthread":
			args = append(args, arg)
			link = append(link, arg)
		case arg == "Paint.o":
			link = append(link, "/objects/Paint.o")
		default:
			link = append(link, arg)
		}
	}
	link = append(link, "--pre-js", "/runtime/pthread.js")
	if err := w.Run(task.Compile, "/work", webrender.Em, append(args, cpp...)...); err != nil {
		return err
	}
	if err := stage(w.Dir+"/Paint.o", out+"/objects/Paint.o"); err != nil {
		return err
	}
	for _, file := range cpp {
		obj := strings.TrimSuffix(filepath.Base(file), ".cpp") + ".o"
		if err := stage(w.Dir+"/"+obj, out+"/objects/"+obj); err != nil {
			return err
		}
	}
	glyphs, err := env.Environment(ctx, linuxroot.Fonts)
	if err != nil {
		return err
	}
	if err := stage(filepath.Join(glyphs, font), out+fallback); err != nil {
		return err
	}
	mounts[webruntime.Name] = "/runtime"
	delete(mounts, webcompiler.Name)
	for name, dest := range mounts {
		root, err := env.Tree(ctx, name)
		if err != nil {
			return err
		}
		paths := []string{""}
		switch name {
		case webskia.Name:
			paths = []string{"/out", "/resources/fonts/Roboto-Regular.ttf"}
		case websdk.Name:
			paths = []string{"/SwiftPlatform", "/apinotes", "/clang/include", "/module.modulemap", "/shims",
				"/emscripten/wasm32/emscripten-libc.modulemap", "/emscripten/wasm32/swiftrt.o"}
			for _, module := range strings.Fields("Swift _Concurrency Observation Synchronization _StringProcessing _RegexParser EmscriptenLibc _Builtin_float Cxx") {
				paths = append(paths, "/emscripten/"+module+".swiftmodule")
			}
			for _, lib := range strings.Fields("Core _Concurrency Observation Synchronization _StringProcessing _RegexParser EmscriptenLibc Cxx CommandLineSupport") {
				paths = append(paths, "/emscripten/libswift"+lib+".a")
			}
		case webrender.Name:
			paths = []string{"/Drawing.o", "/TextBackend.o", "/TextRegistry.o", "/skia_text_backend.o", "/TextRenderingBridge.o"}
		case webframework.Host:
			paths = []string{"/WebHost.o"}
		}
		for _, path := range paths {
			if err := stage(root+path, out+dest+path); err != nil {
				return err
			}
		}
	}
	for _, path := range a.Headers() {
		if err := stage(env.Workspace+"/"+path, out+"/repo/"+path); err != nil {
			return err
		}
	}
	for _, path := range distributionInputs() {
		dest := out + "/licenses/" + filepath.Base(path)
		switch path {
		case packageRoot:
			dest = out
		case shaderHeaders:
			dest = out + "/Shaders"
		}
		if err := stage(env.Workspace+"/"+path, dest); err != nil {
			return err
		}
	}
	// These texts travel with the exact Emscripten archive and port used
	// in the link. No network access is needed to collect them.
	em := w.Install + "/emscripten"
	for name, file := range map[string]string{
		"emscripten": em + "/LICENSE",
		"musl":       em + "/system/lib/libc/musl/COPYRIGHT",
		"emdawn":     out + "/port/webgpu/src/LICENSE",
		"dawn":       out + "/port/webgpu_cpp/LICENSE",
	} {
		if err := stage(file, out+"/licenses/"+name+".txt"); err != nil {
			return err
		}
	}
	for _, lib := range strings.Fields("libcxx libcxxabi libunwind compiler-rt llvm-libc") {
		if err := stage(em+"/system/lib/"+lib+"/LICENSE.TXT", out+"/licenses/"+lib+".txt"); err != nil {
			return err
		}
	}
	spec := struct {
		Swift, Emscripten  webcompiler.Input
		Slang              slang.Release
		Compiler, Linker   string
		Compile, Link, GPU []string
	}{webcompiler.Swift, webcompiler.Emscripten, slang.LinuxRelease, webframework.Compiler, webrender.Em, a.externalFlags(), link, a.gpuObjects()}
	data, err := json.MarshalIndent(spec, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(out+"/build.json", data, 0644)
}
