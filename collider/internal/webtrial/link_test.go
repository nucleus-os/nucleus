package webtrial

import (
	"crypto/sha256"
	"encoding/hex"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/role"
)

func linkBrowser(t *testing.T, d, src, stage, bridge, lib string, objects []string, run runner) {
	ctx := t.Context()
	must := check(t)
	graph := resolveModules(t)
	em := d + "/install/emscripten"
	port := d + "/products/web.emdawn"
	sk := d + "/skia"
	ui := stage == "ui-link" || stage == "land-link" || stage == "pelagia-link" || stage == "notes-link"
	rendering := filepath.Join(filepath.Dir(src), "Sources/WebRendering")
	entry := src + "/draw.cpp"
	if ui {
		entry = rendering + "/WebFrame.cpp"
	}
	flags := []string{
		"--use-port=" + port + "/emdawnwebgpu.port.py", "-std=c++20", "-fwasm-exceptions", "-fno-rtti", "-O2",
		"-I" + sk, "-DSK_GRAPHITE", "-DSK_DAWN", "-DSK_FORCE_8_BYTE_ALIGNMENT", "-DSKVX_DISABLE_SIMD",
		"-DSK_DISABLE_TRACING", "-DSK_TRIVIAL_ABI=[[clang::trivial_abi]]", "-DNDEBUG", "-I" + rendering,
		rendering + "/GraphiteDevice.cpp", entry,
		"--embed-file", sk + "/resources/fonts/Roboto-Regular.ttf@/font.ttf",
		"-sMODULARIZE", "-sEXPORT_ES6", "-sALLOW_MEMORY_GROWTH", "-sSTACK_SIZE=1048576",
		"-sENVIRONMENT=web", "-sEXPORTED_RUNTIME_METHODS=HEAPU8", "--no-entry",
	}
	if !ui || stage == "pelagia-link" {
		flags = append(flags, src+"/Allocation.cpp")
	}
	for _, a := range strings.Fields("skia skcms skshaper skunicode_icu skunicode_core icu harfbuzz freetype2 png zlib") {
		flags = append(flags, sk+"/out/lib"+a+".a")
	}
	output := "draw.mjs"
	if stage == "browser" || stage == "showcase" || ui {
		output = "browser.mjs"
		paint := "browser/Paint.o"
		if stage == "showcase" {
			output = "showcase.mjs"
			paint = "browser/ShowPaint.o"
			flags = append(flags, "-DSHOWCASE", "--embed-file", src+"/landscape/Terrain.sksl@/Terrain.sksl")
		}
		if ui {
			output = "orbit.mjs"
			paint = "browser/UI.o"
			if stage == "land-link" {
				output = "land.mjs"
				paint = "browser/Land.o"
				flags = append(flags, "-sEXPORTED_FUNCTIONS=_reportUI,_closeUI", src+"/Landscape.cpp")
			} else {
				exports := "-sEXPORTED_FUNCTIONS=_closeUI,_installWebHost,_webHostStarted"
				if stage == "notes-link" {
					// Pin Ubuntu's packaged font, independent of user Fontconfig overrides.
					const fallback = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"
					data, err := os.ReadFile(fallback)
					must(err)
					sum := sha256.Sum256(data)
					if hex.EncodeToString(sum[:]) != "9c3dac8639c6f7bf623fe78ef941a8cc47d5147d27a2427b55635ad48ce442b3" {
						t.Fatal("unexpected fonts-dejavu-core input")
					}
					flags = append(flags, "--embed-file", fallback+"@/fallback.ttf")
					exports += ",_webEvent,_releaseWebImages"
					output = "notes.mjs"
					paint = "browser/NotesHost.o"
					flags = append(flags, "browser/FieldNotes.o", src+"/WebImage.cpp", src+"/Recording.cpp", "-I"+sk+"/third_party/libpng")
				}
				if stage == "pelagia-link" {
					output = "pelagia.mjs"
					paint = "browser/Pelagia.o"
				}
				// SwiftRuntime resolves swjs_* by name on the original instance.
				kit := "products/web.javascriptkit/"
				flags = append(flags, exports, "browser/Nucleus.o", "browser/NucleusWebHost.o", "-Wl,--export=__main_argc_argv", "-sINVOKE_RUN=0", "-g2",
					"--js-library", kit+"imports.js",
					kit+"JavaScriptKit.o", kit+"JavaScriptEventLoop.o",
					kit+"_CJavaScriptKit.o", kit+"_CJavaScriptEventLoop.o")
				for _, name := range graph.app {
					flags = append(flags, "browser/"+name+".o")
				}
			}
			flags = append(flags, sk+"/out/libskparagraph.a", "-lswift_RegexParser")
			for _, name := range graph.ui {
				flags = append(flags, "browser/"+name+".o")
			}
			for _, name := range strings.Fields("Tracy TraceBridge SystemTraceMarkers Secure NucleusUI TextBackend TextRegistry skia_text_backend TextRenderingBridge") {
				flags = append(flags, "browser/"+name+".o")
			}
		}
		runtime := d + "/products/web.swift-sdk/emscripten"
		chain, e := role.FindLinuxToolchain(ctx)
		must(e)
		for _, obj := range objects {
			flags = append(flags, "browser/"+filepath.Base(obj))
		}
		if !ui {
			flags = append(flags, "browser/Frame.o", "-sEXPORTED_FUNCTIONS=_batch,_submitFrame,_completeFrame,_render,_serviceJob,_malloc,_free")
		}
		flags = append(flags, "-DTRIAL_RENDERER", "-DBROWSER_RUNTIME", "-I"+bridge, "-I"+bridge+"/include",
			"-I"+chain.Usr()+"/include", paint, "Drawing.o", runtime+"/wasm32/swiftrt.o",
			"-L"+runtime, "-lswiftCore", "-lswift_Concurrency", "-lswiftEmscriptenLibc", "-lswiftCxx",
			"-lswift_StringProcessing", "-lswiftCommandLineSupport",
			"-sDEFAULT_LIBRARY_FUNCS_TO_INCLUDE=$lengthBytesUTF8,$stringToUTF8")
	} else if stage != "draw" {
		output = "unadapted.mjs"
		if stage == "renderer" {
			output = "single.mjs"
			chain, e := role.FindLinuxToolchain(ctx)
			must(e)
			flags = append(flags, "-DTRIAL_RENDERER", "-I"+bridge, "-I"+bridge+"/include",
				"-I"+chain.Usr()+"/include", "Paint.o", "Drawing.o", "CommandLine.o", "Random.o", "Stubs.o",
				"-sEXPORTED_FUNCTIONS=_batch,_submitFrame,_completeFrame,_render")
		}
		flags = append(flags, objects...)
		flags = append(flags, "swift.o", lib+"/wasi/wasm32/swiftrt.o", "-L"+lib+"/wasi",
			"-lswiftCore", "-lswift_Concurrency", "-lswiftSynchronization", "-lswiftWASILibc",
			"-lswift_StringProcessing", "-Wl,--export=batch", "-Wl,--export=submitFrame", "-Wl,--export=completeFrame")
	}
	run(d, em+"/em++", append(flags, "-o", output)...)

}
