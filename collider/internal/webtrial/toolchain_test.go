package webtrial

import (
	"os"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/skia"
)

func prepareSkia(t *testing.T, d, src, stage string, run runner) {
	ctx := t.Context()
	must := check(t)
	em := d + "/install/emscripten"
	port := d + "/emdawnwebgpu_pkg"
	sk := d + "/skia"
	switch stage {
	case "setup", "sdk":
		unpack := func(url, digest string) {
			a, e := acquire.Fetch(ctx, url, digest)
			must(e)
			defer a.Release()
			if strings.HasSuffix(url, "zip") {
				run(d, "unzip", "-qo", a.Path)
			} else {
				run(d, "tar", "-xf", a.Path)
			}
		}
		if stage == "sdk" {
			unpack("https://download.swift.org/swift-6.4.3-release/wasm-sdk/swift-6.4.3-RELEASE/swift-6.4.3-RELEASE_wasm.artifactbundle.tar.gz", "5f24408dc9737ce4cb23b7e3ed4306cabfa02cc02f22ab260b14579b955d4b12")
			return
		}
		unpack("https://storage.googleapis.com/webassembly/emscripten-releases-builds/linux/0c579737e35d4ae5609d3984dbda51ac113f7dff/wasm-binaries.tar.xz", "7f9040402eddaa48a673ba1d4268a83b3271222fe6534d7d579f8607e715ebd0")
		unpack("https://github.com/google/dawn/releases/download/v20261105.214757/emdawnwebgpu_pkg-v20261105.214757.zip", "a6295de2d97473924952f8d09888c08165d753d2ec118622c5303e4fc6d7de7b")
		unpack("https://storage.googleapis.com/chrome-for-testing-public/159.0.8154.59/linux64/chrome-headless-shell-linux64.zip", "175781202ddace36fc99c5f7ea3d610bb43a6e0bebe318ac61fd4480b0d3f693")
		must(skia.LinuxGN.Install(ctx, d+"/gn"))
		must(skia.LinuxNinja.Install(ctx, d+"/ninja"))
		must(os.Symlink("install", d+"/upstream"))
		must(skia.StageSource(ctx, "8545bf8ac90e133321053bad6cce3f8c33788984", []string{"third_party/externals/freetype", "third_party/externals/icu", "third_party/externals/harfbuzz", "third_party/externals/zlib", "third_party/externals/libpng"}, sk))
		run(d, em+"/em++", "--version")
		run(sk, "patch", "--batch", "--fuzz=0", "-p1", "-i", src+"/emdawn.patch")
	case "skia":
		args := `target_cpu="wasm" is_canvaskit=true is_debug=false is_official_build=true is_trivial_abi=true
 skia_emsdk_dir="` + d + `" skia_enable_graphite=true skia_use_dawn=true skia_use_webgpu=true skia_enable_ganesh=false
 skia_use_gl=false skia_use_vulkan=false skia_use_fontconfig=false skia_enable_pdf=false
 skia_use_freetype=true skia_use_system_freetype2=false skia_use_freetype_woff2=false
 skia_use_icu=true skia_use_system_icu=false skia_use_harfbuzz=true skia_use_system_harfbuzz=false
 skia_enable_skshaper=true skia_use_system_zlib=false skia_use_dng_sdk=false skia_use_expat=false
 skia_use_system_libpng=false skia_use_libpng_decode=false skia_use_libpng_encode=false skia_use_libjpeg_turbo_decode=false
 skia_use_libjpeg_turbo_encode=false skia_use_libwebp_decode=false skia_use_libwebp_encode=false
 skia_use_piex=false skia_use_wuffs=false
 extra_cflags=["-sSUPPORT_LONGJMP=wasm","-I` + port + `/webgpu/include","-I` + port + `/webgpu_cpp/include"]`
		run(sk, d+"/gn", "gen", "out", "--args="+args)
		run(sk, d+"/ninja", "-C", "out", "-j12", "skia", "skshaper")

	}
}
