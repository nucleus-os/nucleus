package webapp

import (
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/webrender"
)

// BaseFlags is also used by the minimal C++ and WASI comparison probes.
func BaseFlags(sk, port, rendering, src, entry string, allocation bool) []string {
	flags := []string{
		"--use-port=" + port + "/emdawnwebgpu.port.py", "-std=c++20", "-fwasm-exceptions", "-fno-rtti", "-O2",
		"-I" + sk, "-DSK_GRAPHITE", "-DSK_DAWN", "-DSK_FORCE_8_BYTE_ALIGNMENT", "-DSKVX_DISABLE_SIMD",
		"-DSK_DISABLE_TRACING", "-DSK_TRIVIAL_ABI=[[clang::trivial_abi]]", "-DNDEBUG", "-I" + rendering,
		rendering + "/GraphiteDevice.cpp", entry,
		"--embed-file", sk + "/resources/fonts/Roboto-Regular.ttf@/font.ttf",
		"-sMODULARIZE", "-sEXPORT_ES6", "-sALLOW_MEMORY_GROWTH", "-sSTACK_SIZE=1048576",
		"-sENVIRONMENT=web", "-sEXPORTED_RUNTIME_METHODS=HEAPU8", "--no-entry",
	}
	if allocation {
		flags = append(flags, src+"/Allocation.cpp")
	}
	for _, a := range strings.Fields("skia skcms skshaper skunicode_icu skunicode_core icu harfbuzz freetype2 png zlib") {
		flags = append(flags, sk+"/out/lib"+a+".a")
	}
	return flags
}

func (a application) objects() []string {
	names := slices.Clone(a.Frame)
	if !a.control() {
		names = append(names, a.UI...)
		names = append(names, strings.Fields("Tracy TraceBridge SystemTraceMarkers Secure NucleusUI")...)
	}
	if a.hosted() {
		names = append(names, a.App...)
		names = append(names, "Nucleus")
	}
	var objects []string
	for _, name := range names {
		if a.name == "land" && name == "NucleusUI" {
			objects = append(objects, "NucleusUI.o")
		} else {
			objects = append(objects, "/frameworks/"+name+".o")
		}
	}
	return objects
}

func (a application) link() []string {
	const render = "/repo/" + rendering
	bridge := "/repo/" + webrender.Bridge(a.Modules)
	const runtime = "/sdk/emscripten"
	entry := render + "WebFrame.cpp"
	if a.control() {
		entry = src + "draw.cpp"
	}
	flags := BaseFlags("/skia", "/port", strings.TrimSuffix(render, "/"), strings.TrimSuffix(src, "/"), entry, a.control() || a.name == "pelagia")
	if a.control() {
		flags = append(flags, "-DTRIAL_RENDERER", "Frame.o", "-sEXPORTED_FUNCTIONS=_batch,_submitFrame,_completeFrame,_render,_serviceJob,_malloc,_free")
		if a.name == "showcase" {
			flags = append(flags, "-DSHOWCASE", "--embed-file", src+"landscape/Terrain.sksl@/Terrain.sksl")
		}
	} else {
		flags = append(flags, "/skia/out/libskparagraph.a", "-lswift_RegexParser")
		for _, obj := range strings.Fields("TextBackend TextRegistry skia_text_backend TextRenderingBridge") {
			flags = append(flags, "/render/"+obj+".o")
		}
		if a.generic() {
			flags = append(flags, "/repo/"+assembly+"ApplicationFrame.cpp", "-I/repo/"+assembly)
		} else {
			flags = append(flags, src+"TrialFrame.cpp")
		}
		if a.name == "land" {
			flags = append(flags, "-sEXPORTED_FUNCTIONS=_reportUI,_closeUI", src+"Landscape.cpp")
		} else {
			exports := "-sEXPORTED_FUNCTIONS=_closeUI,_installWebHost,_webHostStarted"
			if a.generic() {
				exports += ",_webEvent,_releaseWebImages"
				flags = append(flags, "--embed-file", fallback+"@/fallback.ttf", render+"WebImage.cpp", "-I/skia/third_party/libpng")
				if a.name == "notes" {
					flags = append(flags, "FieldNotes.o", src+"Recording.cpp")
				} else {
					flags = append(flags, "Client.o")
				}
			}
			flags = append(flags, exports, "/host/WebHost.o", "-Wl,--export=__main_argc_argv", "-sINVOKE_RUN=0", "-g2", "--js-library", "/kit/imports.js", "/kit/JavaScriptKit.o", "/kit/JavaScriptEventLoop.o", "/kit/_CJavaScriptKit.o", "/kit/_CJavaScriptEventLoop.o")
		}
	}
	flags = append(flags, a.objects()...)
	return append(flags, "-DBROWSER_RUNTIME", "-I"+bridge, "-I"+bridge+"/include", "-I"+webrender.Include, "Paint.o", "/render/Drawing.o", runtime+"/wasm32/swiftrt.o", "-L"+runtime, "-lswiftCore", "-lswift_Concurrency", "-lswiftEmscriptenLibc", "-lswiftCxx", "-lswift_StringProcessing", "-lswiftCommandLineSupport", "-sDEFAULT_LIBRARY_FUNCS_TO_INCLUDE=$lengthBytesUTF8,$stringToUTF8", "-o", "out/"+a.name+".mjs")
}
