package webtrial

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/wasm/bindings"
)

func kitIncludes(out string) []string {
	return []string{"-I", out + "/Sources/_CJavaScriptKit/include", "-I", out + "/Sources/_CJavaScriptEventLoop/include"}
}

// Use the same source and JS runtime as wasm.app. The object ABI and libc
// belong to the Emscripten toolchain, including both C support libraries.
func buildKit(t *testing.T, d, out, bin string, flags []string, run runner) {
	must := check(t)
	a, err := acquire.Fetch(t.Context(), "https://codeload.github.com/swiftwasm/JavaScriptKit/tar.gz/"+bindings.KitRevision, bindings.KitDigest)
	must(err)
	defer a.Release()
	const prefix = "JavaScriptKit-" + bindings.KitRevision + "/"
	const runtime = "Plugins/PackageToJS/Templates/runtime.mjs"
	run(out, "tar", "-xzf", a.Path, "--strip-components=1", prefix+"Sources", prefix+runtime)
	data, err := os.ReadFile(out + "/" + runtime)
	must(err)
	must(os.WriteFile(d+"/runtime.mjs", data, 0644))
	// emcc resolves by field name even for imports outside env. Declare
	// only the two explicit upstream namespaces. The instance receives
	// those imports directly and must never call an env substitute.
	var library strings.Builder
	library.WriteString("addToLibrary({\n")
	for _, source := range []struct{ path, pattern string }{
		{"_CJavaScriptKit/include/_CJavaScriptKit.h", `IMPORT_JS_FUNCTION\((swjs_\w+),`},
		{"JavaScriptKit/BridgeJSIntrinsics.swift", `module: "bjs", name: "(swift_js_\w+)"`},
	} {
		input, err := os.ReadFile(out + "/Sources/" + source.path)
		must(err)
		for _, m := range regexp.MustCompile(source.pattern).FindAllStringSubmatch(string(input), -1) {
			library.WriteString(m[1] + ": function() { throw Error('unexpected env import " + m[1] + "') },\n")
		}
	}
	library.WriteString("})\n")
	must(os.WriteFile(out+"/imports.js", []byte(library.String()), 0644))
	flags = append(flags, kitIncludes(out)...)
	for _, name := range []string{"JavaScriptKit", "JavaScriptEventLoop"} {
		c := "_C" + name
		input := "Sources/" + c + "/" + c + ".c"
		if name == "JavaScriptKit" {
			// Upstream gates the three full-Swift callbacks on __wasi__.
			// Keep the real libc and target macros for this object.
			code, err := os.ReadFile(out + "/" + input)
			must(err)
			source := replaceOnce(t, string(code), "# if defined(__wasi__) && !defined(__EMBEDDED_SWIFT__)", "# if defined(__EMSCRIPTEN__) && !defined(__EMBEDDED_SWIFT__)\n#include <stdbool.h>")
			input = c + ".c"
			must(os.WriteFile(out+"/"+input, []byte(source), 0644))
		}
		run(out, d+"/install/emscripten/emcc", "-O2", "-I", "Sources/"+c+"/include", "-c", input, "-o", c+".o")
		args := append(flags, "-module-name", name, "-emit-module", "-emit-module-path", name+".swiftmodule", "-o", name+".o")
		if name == "JavaScriptKit" {
			args = append(args, "-enable-experimental-feature", "Extern")
		}
		must(filepath.WalkDir(out+"/Sources/"+name, func(path string, e os.DirEntry, err error) error {
			if err != nil {
				return err
			}
			if e.IsDir() && strings.HasSuffix(path, ".docc") {
				return filepath.SkipDir
			}
			// Only the main executor is available in this single-thread SDK.
			// Worker sources require Synchronization even without wasi_pthread.
			if name == "JavaScriptEventLoop" && (strings.HasPrefix(e.Name(), "WebWorker") || e.Name() == "JSRemote.swift" || e.Name() == "JSSending.swift") {
				return nil
			}
			if strings.HasSuffix(path, ".swift") && e.Name() != "Macros.swift" {
				args = append(args, path)
			}
			return nil
		}))
		run(out, bin+"/swiftc", args...)
	}
}
