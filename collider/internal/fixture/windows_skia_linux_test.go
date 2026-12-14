package fixture

import (
	"crypto/sha256"
	"fmt"
	"io"
	"os"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
)

const windowsSkiaPin = "8545bf8ac90e133321053bad6cce3f8c33788984"
const windowsDawnPin = "afdeef949122882257993ac2d154b64095949386"
const dependencyRoot = "/windows"
const dependencyOutput = "/out"

// clang-cl otherwise records the wall clock in each COFF member, even
// when the archive index and final PE use deterministic linking.
const dependencyCompilerEnv = "CL=/Brepro"

var windowsGraphicsPatches = []string{"skia-windows-llvm.patch", "skia-ninja.patch", "dawn-prebuilt.patch"}

// Each GN directory is an incremental local build for exactly one dependency
// configuration. Launch policy, application code and packaged DLLs are downstream.
func windowsGraphicsInputs(vulkan, text bool) identity.Inputs {
	features := "skia_use_icu=false skia_use_harfbuzz=false"
	extra := ""
	if text {
		features = "skia_use_icu=true skia_use_harfbuzz=true skia_use_system_icu=false skia_use_system_harfbuzz=false skia_enable_skshaper=true skia_enable_skparagraph=true skia_enable_skunicode=true"
		// Both static ICU archives export these private helpers without a
		// version suffix. Keep each caller with its own implementation.
		for _, name := range []string{"uprv_getDefaultCodepage", "uprv_detectWindowsTimeZone", "uprv_getWindowsTimeZoneInfo"} {
			extra += fmt.Sprintf(`,"/D%s=skia_%s"`, name, name)
		}
	}
	flags := fmt.Sprintf(`target_os="win" target_cpu="x64" is_debug=false is_official_build=true clang_win="/usr/lib/llvm-21" clang_win_version="21" win_sdk="%s" win_sdk_version="10.0.26100" win_vc="%s/ms/VC" win_toolchain_version="14.44.17.14"
extra_cflags=["/MD","--target=x86_64-unknown-windows-msvc"%s]
dawn_enable_d3d12=true dawn_enable_vulkan=false dawn_msvc_runtime_library="MultiThreadedDLL"
skia_enable_graphite=true skia_use_dawn=true skia_enable_ganesh=false skia_use_vulkan=%t skia_use_partition_alloc=false
%s skia_use_expat=false skia_enable_pdf=false skia_use_xps=false skia_use_zlib=false skia_use_wuffs=false
skia_use_libjpeg_turbo_decode=false skia_use_libjpeg_turbo_encode=false skia_use_libpng_decode=false skia_use_libpng_encode=false skia_use_libwebp_decode=false skia_use_libwebp_encode=false`, dependencyRoot+"/ms/Windows Kits/10", dependencyRoot, extra, vulkan, features)
	return identity.Inputs{
		Task: "fixture.windows.dawn", Role: "linux-x86_64",
		Arguments: []string{flags, dependencyOutput, dependencyCompilerEnv},
		Outputs:   []string{"dawn_combined.lib", "gen/third_party/dawn/include"},
		Consumed:  map[string]string{"skia": windowsSkiaPin, "dawn": windowsDawnPin},
		Tools:     map[string]string{},
	}
}

func windowsDawnInputs() identity.Inputs {
	return windowsGraphicsInputs(false, false)
}

func windowsSkiaInputs(combined bool, dawnKey, patch string) identity.Inputs {
	inputs := windowsGraphicsInputs(combined, true)
	inputs.Task = "fixture.windows.skia"
	inputs.Outputs = []string{"skia.lib", "skcms.lib", "skparagraph.lib", "skshaper.lib", "skunicode_core.lib", "skunicode_icu.lib", "icu.lib", "harfbuzz.lib", "icudtl.dat"}
	inputs.Consumed["dawn"] = dawnKey
	inputs.Consumed["consumer"] = patch
	return inputs
}

func windowsGraphicsKey(t *testing.T, inputs identity.Inputs) string {
	t.Helper()
	key, _, err := inputs.Key()
	if err != nil {
		t.Fatal(err)
	}
	return key
}

func windowsFileDigest(t *testing.T, path string) string {
	t.Helper()
	f, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		t.Fatal(err)
	}
	return fmt.Sprintf("%x", h.Sum(nil))
}

func windowsDependencyInputs(t *testing.T, root, fixture string) identity.Inputs {
	t.Helper()
	inputs := windowsDawnInputs()
	for _, name := range windowsGraphicsPatches {
		inputs.Consumed[name] = windowsFileDigest(t, fixture+"/"+name)
	}
	for _, tool := range []string{"native-tools/gn", "native-tools/ninja", "VisualStudio.vsman", "xwin", "/usr/lib/llvm-21/bin/clang-cl", "/usr/lib/llvm-21/bin/llvm-lib", "/usr/lib/llvm-21/bin/lld-link", "/usr/bin/cmake", "/usr/bin/python3"} {
		path := tool
		if !strings.HasPrefix(tool, "/") {
			path = root + "/" + tool
		}
		inputs.Tools[tool] = windowsFileDigest(t, path)
	}
	return inputs
}

func windowsBuild(t *testing.T, root, fixture string, combined bool) (string, string) {
	inputs := windowsSkiaInputs(combined, windowsGraphicsKey(t, windowsDependencyInputs(t, root, fixture)), windowsFileDigest(t, fixture+"/skia-dawn-product.patch"))
	key := windowsGraphicsKey(t, inputs)
	t.Logf("Windows Skia dependency key %s", key)
	return root + "/skia-build-" + key, inputs.Arguments[0]
}

func TestWindowsSkiaKeys(t *testing.T) {
	dawn := windowsGraphicsKey(t, windowsDawnInputs())
	base := windowsGraphicsKey(t, windowsSkiaInputs(false, dawn, "patch"))
	if windowsGraphicsKey(t, windowsGraphicsInputs(false, true)) == dawn {
		t.Fatal("text libraries must affect the consumer build arguments")
	}
	combined := windowsGraphicsKey(t, windowsSkiaInputs(true, dawn, "patch"))
	if base == combined {
		t.Fatal("Vulkan reused the D3D12-only archive")
	}
	for _, mutate := range []func(*identity.Inputs){
		func(i *identity.Inputs) { i.Role = "other-host" },
		func(i *identity.Inputs) { i.Arguments[0] = strings.Replace(i.Arguments[0], "/MD", "/MT", 1) },
		func(i *identity.Inputs) { i.Consumed["dawn"] = "changed" },
		func(i *identity.Inputs) { i.Tools["native-tools/gn"] = "changed" },
	} {
		inputs := windowsDawnInputs()
		mutate(&inputs)
		changed := windowsGraphicsKey(t, inputs)
		if changed == dawn || windowsGraphicsKey(t, windowsSkiaInputs(false, changed, "patch")) == base {
			t.Fatal("dependency change reused the original build")
		}
	}
	if windowsGraphicsKey(t, windowsSkiaInputs(false, dawn, "patch")) != base {
		t.Fatal("switching back lost the original build")
	}
}
