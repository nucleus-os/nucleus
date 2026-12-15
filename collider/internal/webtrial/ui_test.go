package webtrial

import (
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"testing"
)

// Embed the same shader bytes the independent immediate-mode reference
// loads. Neither application needs a filesystem API to author a view.
func landscapeSources(t *testing.T, src, out string) []string {
	files, err := filepath.Glob(src + "/landscape/*.swift")
	check(t)(err)
	source, err := os.ReadFile(src + "/landscape/Terrain.sksl")
	check(t)(err)
	generated := out + "/TerrainSource.swift"
	check(t)(os.WriteFile(generated, []byte("let terrainSource = "+strconv.Quote(string(source))+"\n"), 0644))
	return append(files, generated)
}

func textNative(t *testing.T, root, d, include string, run func(string, string, ...string)) {
	out := d + "/browser"
	text := root + "/core/render-cxx/skia"
	bridge := root + "/core/swift/Sources/TextRenderingBridge"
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
	registry := replaceOnce(t, string(source), "#include <fontconfig/fontconfig.h>", "#include <include/core/SkData.h>")
	registry = replaceOnce(t, registry, "SkFontMgr_fontconfig.h", "SkFontMgr_data.h")
	registry = replaceOnce(t, registry, `"Inter", "Cantarell"`, `"Roboto", "Cantarell"`)
	registry = replaceOnce(t, registry, `return SkFontMgr_New_FontConfig(
      FcConfigReference(FcConfigGetCurrent()),
      SkFontScanner_Make_FreeType());`, `auto data = SkData::MakeFromFileName("`+font+`");
  #ifdef __EMSCRIPTEN__
  if (auto fallback = SkData::MakeFromFileName("/fallback.ttf")) {
    sk_sp<SkData> fonts[] = {data, fallback};
    return SkFontMgr_New_Custom_Data(fonts);
  }
  #endif
  return SkFontMgr_New_Custom_Data({&data, 1});`)
	if err := os.WriteFile(out+"/TextRegistry.cpp", []byte(registry), 0644); err != nil {
		t.Fatal(err)
	}
}

func uiImports(root, out string) []string {
	return []string{"-Xcc", "-fmodule-map-file=" + root + "/bindings/tracy/Sources/TracyBridge/include/TracyBridge.modulemap",
		"-Xcc", "-fmodule-map-file=" + out + "/Secure.modulemap"}
}

func buildUI(t *testing.T, root, d, out, bin, stage string, flags []string, run func(string, string, ...string)) {
	must := func(err error) {
		if err != nil {
			t.Fatal(err)
		}
	}
	graph := resolveModules(t)
	secure := filepath.Join(root, graph.graph.Module("SecureMemoryC").Path)
	tracy := root + "/bindings/tracy/Sources/TracyBridge"
	flags = append(flags, uiImports(root, out)...)
	build := func(name string, files []string) {
		if len(files) == 0 {
			t.Fatal(name)
		}
		t.Log("Building", name)
		args := append(flags, graph.arguments(name)...)
		run(out, bin+"/swiftc", append(args, files...)...)
	}
	if stage == "ui-deps" {
		em := d + "/install/emscripten/"
		must(os.WriteFile(out+"/Secure.modulemap", []byte(`module SecureMemoryC { header "`+secure+`/include/SecureMemoryC.h" export * }`), 0644))
		run(out, em+"emcc", "-O2", "-I"+secure+"/include", "-c", secure+"/SecureMemoryC.c", "-o", "Secure.o")
		for _, name := range []string{"TraceBridge", "SystemTraceMarkers"} {
			run(out, em+"em++", "-std=c++20", "-O2", "-I"+tracy+"/include", "-c", tracy+"/"+name+".cpp", "-o", name+".o")
		}
		build("Tracy", []string{root + "/bindings/tracy/Sources/Tracy/Trace.swift"})
		for _, name := range graph.ui {
			build(name, graph.sources(t, root, name))
		}
		return
	}
	// The experimental Emscripten stdlib lacks Foundation, Observation
	// and Synchronization. Keep the trial edits out of the native sources.
	dir := out + "/ui"
	must(os.MkdirAll(dir, 0755))
	files := graph.sources(t, root, "NucleusUI")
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
		if !omit.Match(data) {
			inputs = append(inputs, file)
			continue
		}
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
