package webtrial

import (
	"path/filepath"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/webapp"
)

func linkBrowser(t *testing.T, d, src, stage, bridge, lib string, objects []string, run runner) {
	ctx := t.Context()
	must := check(t)
	em := d + "/install/emscripten"
	port := d + "/products/web.emdawn"
	sk := d + "/products/web.skia"
	rendering := filepath.Join(filepath.Dir(src), "Sources/WebRendering")
	flags := webapp.BaseFlags(sk, port, rendering, src, src+"/draw.cpp", true)
	output := "draw.mjs"
	if stage != "draw" {
		output = "unadapted.mjs"
		if stage == "renderer" {
			output = "single.mjs"
			chain, e := role.FindLinuxToolchain(ctx)
			must(e)
			flags = append(flags, "-DTRIAL_RENDERER", "-I"+bridge, "-I"+bridge+"/include",
				"-I"+chain.Usr()+"/include", "Paint.o", "products/web.renderer/Drawing.o", "CommandLine.o", "Random.o", "Stubs.o",
				"-sEXPORTED_FUNCTIONS=_batch,_submitFrame,_completeFrame,_render")
		}
		flags = append(flags, objects...)
		flags = append(flags, "swift.o", lib+"/wasi/wasm32/swiftrt.o", "-L"+lib+"/wasi",
			"-lswiftCore", "-lswift_Concurrency", "-lswiftSynchronization", "-lswiftWASILibc",
			"-lswift_StringProcessing", "-Wl,--export=batch", "-Wl,--export=submitFrame", "-Wl,--export=completeFrame")
	}
	run(d, em+"/em++", append(flags, "-o", output)...)

}
