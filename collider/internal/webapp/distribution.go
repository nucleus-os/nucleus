package webapp

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/webcompiler"
	"github.com/nucleus-os/nucleus/collider/internal/webframework"
	"github.com/nucleus-os/nucleus/collider/internal/webrender"
	"github.com/nucleus-os/nucleus/collider/internal/webruntime"
	"github.com/nucleus-os/nucleus/collider/internal/websdk"
	"github.com/nucleus-os/nucleus/collider/internal/webskia"
	"github.com/nucleus-os/nucleus/collider/internal/webtools"
)

const Distribution = "web.distribution"
const packageRoot = "platforms/web/Package"
const clientLock = "integration-tests/web-client/Package.resolved"

type sdkPin struct {
	Version  string `json:"version"`
	Revision string `json:"revision"`
}

// SwiftPM selects the native dependency. Ship only its immutable SDK
// identity, without the client's manifest or transitive dependencies.
func nativePin(path string) (sdkPin, error) {
	var lock struct {
		Pins []struct {
			Identity, Location, Kind string
			State                    sdkPin
		}
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return sdkPin{}, err
	}
	if err := json.Unmarshal(data, &lock); err != nil {
		return sdkPin{}, err
	}
	var selected sdkPin
	for _, p := range lock.Pins {
		if p.Identity != "nucleus-sdk" {
			continue
		}
		if selected.Version != "" || p.Kind != "remoteSourceControl" || p.Location != "https://github.com/nucleus-os/nucleus-sdk" ||
			!regexp.MustCompile(`^[0-9]+\.[0-9]+\.[0-9]+$`).MatchString(p.State.Version) ||
			!regexp.MustCompile(`^[a-f0-9]{40}$`).MatchString(p.State.Revision) {
			return sdkPin{}, fmt.Errorf("invalid or duplicate nucleus-sdk pin in %s", path)
		}
		selected = p.State
	}
	if selected.Version == "" {
		return sdkPin{}, fmt.Errorf("missing nucleus-sdk pin in %s", path)
	}
	return selected, nil
}

func distributionInputs() []string {
	files := []string{packageRoot, "LICENSE", "NOTICE"}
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

// Compile the generic host once. Derive offline link arguments from the
// same recipe as the browser controls, without exporting a Skia source tree.
func (a application) distribute(ctx context.Context, env *task.Env, w *webtools.Workspace, mounts map[string]string) error {
	pin, err := nativePin(filepath.Join(env.Workspace, clientLock))
	if err != nil {
		return err
	}
	out := w.Dir + "/out"
	var cpp, link []string
	args := []string{"-c"}
	for _, arg := range a.link() {
		switch {
		case strings.HasSuffix(arg, ".cpp"):
			cpp = append(cpp, arg)
			link = append(link, "/objects/"+strings.TrimSuffix(filepath.Base(arg), ".cpp")+".o")
		case strings.HasPrefix(arg, "-I"), strings.HasPrefix(arg, "-D"), arg == "-std=c++20", arg == "-fno-rtti":
			args = append(args, arg)
		case strings.HasPrefix(arg, "--use-port="), arg == "-O2", arg == "-fwasm-exceptions":
			args = append(args, arg)
			link = append(link, arg)
		case arg == "-g2":
			// Debug names belong outside the shipped application.
		case arg == "Paint.o":
			link = append(link, "/objects/Paint.o")
		default:
			link = append(link, strings.ReplaceAll(arg, fallback, "/objects/fallback.ttf"))
		}
	}
	link = append(link, "-sDYNAMIC_EXECUTION=0")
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
	if err := stage(fallback, out+"/objects/fallback.ttf"); err != nil {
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
			for _, module := range strings.Fields("Swift _Concurrency _StringProcessing _RegexParser EmscriptenLibc _Builtin_float Cxx") {
				paths = append(paths, "/emscripten/"+module+".swiftmodule")
			}
			for _, lib := range strings.Fields("Core _Concurrency _StringProcessing _RegexParser EmscriptenLibc Cxx CommandLineSupport") {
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
	for _, path := range []string{a.Trace() + "/include", a.Path("SecureMemoryC") + "/include"} {
		if err := stage(env.Workspace+"/"+path, out+"/repo/"+path); err != nil {
			return err
		}
	}
	for _, path := range distributionInputs() {
		dest := out + "/licenses/" + filepath.Base(path)
		if path == packageRoot {
			dest = out
		}
		if err := stage(env.Workspace+"/"+path, dest); err != nil {
			return err
		}
	}
	// These texts travel with the exact Emscripten archive and port used
	// in the link. No network access is needed to collect them.
	em := w.Dir + "/install/emscripten"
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
		Nucleus           sdkPin
		Swift, Emscripten websdk.Input
		Compiler, Linker  string
		Compile, Link     []string
	}{pin, websdk.Swift, websdk.Emscripten, webframework.Compiler, webrender.Em, a.externalFlags(), link}
	data, err := json.MarshalIndent(spec, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(out+"/build.json", data, 0644)
}
