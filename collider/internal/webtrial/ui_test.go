package webtrial

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

var uiDeps = []string{
	"frameworks/typography/TextEditing",
	"foundation/Input", "foundation/Time", "frameworks/animation/Animation",
	"frameworks/typography/Typography", "core/swift/Layers", "core/swift/RenderHost",
	"core/swift/AppHostBundle",
}

func textNative(t *testing.T, root, d, include string, run func(string, string, ...string)) {
	out := d + "/browser"
	text := root + "/core/render-cxx/skia"
	bridge := root + "/core/swift/Sources/NucleusTextRenderingBridge"
	trialFont(t, text, out, "/font.ttf")
	for _, file := range []string{out + "/TextRegistry.cpp", text + "/skia_text_backend.cpp", bridge + "/TextRenderingBridge.cpp"} {
		run(out, d+"/install/emscripten/em++", "-c", "-O2", "-std=c++20", "-fwasm-exceptions", "-fno-rtti",
			"-I"+text+"/include", "-I"+bridge+"/include", "-I"+include, "-I"+d+"/skia", "-DSK_GRAPHITE",
			"-I"+d+"/skia/third_party/externals/icu/source/common",
			"-DSK_DAWN", "-DSK_FORCE_8_BYTE_ALIGNMENT", "-DSKVX_DISABLE_SIMD", "-DSK_DISABLE_TRACING",
			"-DSK_TRIVIAL_ABI=[[clang::trivial_abi]]", "-DNDEBUG", file)
	}
}

func trialFont(t *testing.T, text, out, font string) {
	source, err := os.ReadFile(text + "/TextRegistry.cpp")
	if err != nil {
		t.Fatal(err)
	}
	registry := strings.Replace(string(source), "#include <fontconfig/fontconfig.h>", "#include <include/core/SkData.h>", 1)
	registry = strings.Replace(registry, "SkFontMgr_fontconfig.h", "SkFontMgr_data.h", 1)
	registry = strings.Replace(registry, `"Inter", "Cantarell"`, `"Roboto", "Cantarell"`, 1)
	registry = strings.Replace(registry, `return SkFontMgr_New_FontConfig(
      FcConfigReference(FcConfigGetCurrent()),
      SkFontScanner_Make_FreeType());`, `auto data = SkData::MakeFromFileName("`+font+`");
  return SkFontMgr_New_Custom_Data({&data, 1});`, 1)
	if err := os.WriteFile(out+"/TextRegistry.cpp", []byte(registry), 0644); err != nil {
		t.Fatal(err)
	}
}

func uiImports(root, out string) []string {
	return []string{"-Xcc", "-fmodule-map-file=" + root + "/swift-tracy/Sources/TracyBridge/include/TracyBridge.modulemap",
		"-Xcc", "-fmodule-map-file=" + out + "/Secure.modulemap"}
}

func buildUI(t *testing.T, root, d, out, bin, stage string, flags []string, run func(string, string, ...string)) {
	must := func(err error) {
		if err != nil {
			t.Fatal(err)
		}
	}
	secure := root + "/frameworks/typography/Sources/NucleusSecureMemoryC"
	tracy := root + "/swift-tracy/Sources/TracyBridge"
	flags = append(flags, uiImports(root, out)...)
	build := func(name string, files []string) {
		if len(files) == 0 {
			t.Fatal(name)
		}
		t.Log("Building", name)
		args := append(flags, "-module-name", name, "-emit-module", "-emit-module-path", name+".swiftmodule", "-o", name+".o")
		if name == "NucleusAppHostBundle" {
			args = append(args, "-enable-upcoming-feature", "InternalImportsByDefault")
		}
		run(out, bin+"/swiftc", append(args, files...)...)
	}
	if stage == "ui-deps" {
		em := d + "/install/emscripten/"
		must(os.WriteFile(out+"/Secure.modulemap", []byte(`module NucleusSecureMemoryC { header "`+secure+`/include/NucleusSecureMemoryC.h" export * }`), 0644))
		run(out, em+"emcc", "-O2", "-I"+secure+"/include", "-c", secure+"/NucleusSecureMemoryC.c", "-o", "Secure.o")
		for _, name := range []string{"TraceBridge", "SystemTraceMarkers"} {
			run(out, em+"em++", "-std=c++20", "-O2", "-I"+tracy+"/include", "-c", tracy+"/"+name+".cpp", "-o", name+".o")
		}
		build("Tracy", []string{root + "/swift-tracy/Sources/Tracy/Trace.swift"})
		for _, path := range uiDeps {
			name := "Nucleus" + filepath.Base(path)
			files, err := filepath.Glob(root + "/" + filepath.Dir(path) + "/Sources/" + name + "/*.swift")
			must(err)
			build(name, files)
		}
		return
	}
	// The experimental Emscripten stdlib lacks Foundation, Observation
	// and Synchronization. Keep the trial edits out of the native sources.
	dir := out + "/ui"
	must(os.MkdirAll(dir, 0755))
	files, err := filepath.Glob(root + "/core/swift/Sources/NucleusUI/*.swift")
	must(err)
	var inputs []string
	omit := regexp.MustCompile(`(?m)^.*(ownedObservationTokens|cancelOwnedObservations\(\)).*\n`)
	for _, file := range files {
		name := filepath.Base(file)
		if name == "GraphicsContext.swift" {
			inputs = append(inputs, effectContext(t, root, dir, file))
			continue
		}
		if name == "RetainedObservation.swift" {
			continue
		}
		data, err := os.ReadFile(file)
		must(err)
		source := omit.ReplaceAllString(string(data), "")
		path := dir + "/" + name
		must(os.WriteFile(path, []byte(source), 0644))
		inputs = append(inputs, path)
	}
	build("NucleusUI", inputs)
}

func effectContext(t *testing.T, root, dir, file string) string {
	read := func(path string) []byte {
		data, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		return data
	}
	path := dir + "/GraphicsContext.swift"
	source := append(read(file), read(root+"/platforms/web/trial/EffectRecording.swift")...)
	if err := os.WriteFile(path, source, 0644); err != nil {
		t.Fatal(err)
	}
	return path
}
