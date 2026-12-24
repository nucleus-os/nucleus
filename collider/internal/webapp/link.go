package webapp

import (
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/webrender"
)

func baseFlags(sk, port, rendering string) []string {
	flags := []string{
		"--use-port=" + port + "/emdawnwebgpu.port.py", "-std=c++20", "-fwasm-exceptions", "-fno-rtti", "-O2",
		"-I" + sk, "-DSK_GRAPHITE", "-DSK_DAWN", "-DSK_FORCE_8_BYTE_ALIGNMENT", "-DSKVX_DISABLE_SIMD",
		"-DSK_DISABLE_TRACING", "-DSK_TRIVIAL_ABI=[[clang::trivial_abi]]", "-DNDEBUG", "-I" + rendering,
		rendering + "/GraphiteDevice.cpp", rendering + "/WebFrame.cpp",
		"--embed-file", sk + "/resources/fonts/Roboto-Regular.ttf@/font.ttf",
		"-sMODULARIZE", "-sEXPORT_ES6", "-sALLOW_MEMORY_GROWTH", "-sSTACK_SIZE=1048576",
		"-sENVIRONMENT=web", "-sEXPORTED_RUNTIME_METHODS=HEAPU8", "--no-entry",
	}

	for _, a := range strings.Fields("skia skcms skshaper skunicode_icu skunicode_core icu harfbuzz freetype2 png zlib") {
		flags = append(flags, sk+"/out/lib"+a+".a")
	}
	return flags
}

func (a application) objects() []string {
	names := slices.Clone(a.Frame)
	names = append(names, a.UI...)
	names = append(names, strings.Fields("Tracy TraceBridge SystemTraceMarkers Secure NucleusUI")...)
	names = append(names, a.App...)
	// The host composites application textures whether or not one draws any.
	names = append(names, "Nucleus", "WebImages")
	return frameworkObjects(names)
}

// gpuObjects are what only an application that uses the GPU products links.
func (a application) gpuObjects() []string {
	return frameworkObjects(slices.DeleteFunc(slices.Clone(a.GPU), func(name string) bool { return name == "WebImages" }))
}

func frameworkObjects(names []string) []string {
	var objects []string
	for _, name := range names {
		objects = append(objects, "/frameworks/"+name+".o")
	}
	return objects
}

func (a application) link() []string {
	const render = "/repo/" + rendering
	bridge := "/repo/" + webrender.Bridge(a.Modules)
	const runtime = "/sdk/emscripten"
	flags := baseFlags("/skia", "/port", strings.TrimSuffix(render, "/"))
	flags = append(flags, "/skia/out/libskparagraph.a", "-lswift_RegexParser", "-lswiftObservation", "-lswiftSynchronization")
	for _, obj := range strings.Fields("TextBackend TextRegistry skia_text_backend TextRenderingBridge") {
		flags = append(flags, "/render/"+obj+".o")
	}
	flags = append(flags, "/repo/"+assembly+"ApplicationFrame.cpp", "-I/repo/"+assembly)
	const exports = "-sEXPORTED_FUNCTIONS=_closeUI,_installWebHost,_webHostStarted,_webEvent,_prepareUIFrame,_releaseWebImages"
	flags = append(flags, "--embed-file", fallback+"@/fallback.ttf", render+"WebImage.cpp", "-I/skia/third_party/libpng", "Client.o")
	flags = append(flags, exports, "/host/WebHost.o", "-Wl,--export=__main_argc_argv", "-sINVOKE_RUN=0", "--js-library", "/kit/imports.js", "/kit/JavaScriptKit.o", "/kit/JavaScriptEventLoop.o", "/kit/_CJavaScriptKit.o", "/kit/_CJavaScriptEventLoop.o")
	flags = append(flags, a.objects()...)
	return append(flags, "-I"+bridge, "-I"+bridge+"/include", "-I"+webrender.Include, "Paint.o", "/render/Drawing.o", runtime+"/wasm32/swiftrt.o", "-L"+runtime, "-lswiftCore", "-lswift_Concurrency", "-lswiftEmscriptenLibc", "-lswiftCxx", "-lswift_StringProcessing", "-lswiftCommandLineSupport", "-sDEFAULT_LIBRARY_FUNCS_TO_INCLUDE=$lengthBytesUTF8,$stringToUTF8", "-o", "out/app.mjs")
}
