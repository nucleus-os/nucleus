package webapp

import (
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/webrender"
)

func (a application) objects() []string {
	names := slices.Clone(a.Frame)
	names = append(names, a.UI...)
	names = append(names, strings.Fields("TraceBridge SystemTraceMarkers Secure BitmeadowUI")...)
	names = append(names, a.App...)
	// The host composites application textures whether or not one draws any.
	names = append(names, "Bitmeadow", "WebImages")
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

func (a application) link(fontPath, output string) []string {
	const render = "/repo/" + rendering
	bridge := "/repo/" + webrender.Bridge(a.Modules)
	const runtime = "/sdk/emscripten"
	flags := append(webrender.GraphiteFlags(render), render+"WebGraphite.cpp", render+"RenderThread.cpp", "-I/skia/third_party/libpng",
		"--embed-file", "/skia/resources/fonts/Roboto-Regular.ttf@/font.ttf", "-sENVIRONMENT=web,worker",
		"-pthread", "-g2", "-Wl,--export-memory", "-sPTHREAD_POOL_SIZE=1", "-sALLOW_BLOCKING_ON_MAIN_THREAD=0",
		"-sDYNAMIC_EXECUTION=0", "-Wl,--export=openRenderer", "-Wl,--export=drawRevision", "-Wl,--export=finishRevision",
		"-Wl,--export=closeRenderer", "-Wl,--export=submittedUIFrame", "-Wl,--export=completeUIFrame")
	flags = append(flags, "/skia/out/libskparagraph.a", "-lswift_RegexParser", "-lswiftObservation", "-lswiftSynchronization")
	for _, obj := range strings.Fields("TextBackend TextRegistry skia_text_backend TextRenderingBridge") {
		flags = append(flags, "/render/"+obj+".o")
	}
	const exports = "-sEXPORTED_FUNCTIONS=_closeUI,_installWebHost,_webHostStarted,_webEvent,_prepareUIFrame,_uiFrame,_releaseWebImages"
	flags = append(flags, "--embed-file", fontPath+"@/fallback.ttf", "Client.o")
	flags = append(flags, exports, "/host/WebHost.o", "-Wl,--export=__main_argc_argv", "-sINVOKE_RUN=0", "--js-library", "/kit/imports.js", "/kit/JavaScriptKit.o", "/kit/JavaScriptEventLoop.o", "/kit/_CJavaScriptKit.o", "/kit/_CJavaScriptEventLoop.o")
	flags = append(flags, a.objects()...)
	return append(flags, "-I"+bridge, "-I"+bridge+"/include", "-I"+webrender.Include, "Paint.o", "/render/Drawing.o", runtime+"/wasm32/swiftrt.o", "-L"+runtime, "-lswiftCore", "-lswift_Concurrency", "-lswiftEmscriptenLibc", "-lswiftCxx", "-lswift_StringProcessing", "-lswiftCommandLineSupport", "-sDEFAULT_LIBRARY_FUNCS_TO_INCLUDE=$lengthBytesUTF8,$stringToUTF8", "-o", output)
}
