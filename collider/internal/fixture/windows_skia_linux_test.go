package fixture

import (
	"bytes"
	"crypto/sha256"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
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
func windowsSkiaInputs(combined bool) identity.Inputs {
	flags := fmt.Sprintf(`target_os="win" target_cpu="x64" is_debug=false is_official_build=true clang_win="/usr/lib/llvm-21" clang_win_version="21" win_sdk="%s" win_sdk_version="10.0.26100" win_vc="%s/ms/VC" win_toolchain_version="14.44.17.14"
extra_cflags=["/MD","--target=x86_64-unknown-windows-msvc"]
dawn_enable_d3d12=true dawn_enable_vulkan=false dawn_msvc_runtime_library="MultiThreadedDLL"
skia_enable_graphite=true skia_use_dawn=true skia_enable_ganesh=false skia_use_vulkan=%t skia_use_partition_alloc=false
skia_use_icu=false skia_use_harfbuzz=false skia_use_expat=false skia_enable_pdf=false skia_use_xps=false skia_use_zlib=false skia_use_wuffs=false
skia_use_libjpeg_turbo_decode=false skia_use_libjpeg_turbo_encode=false skia_use_libpng_decode=false skia_use_libpng_encode=false skia_use_libwebp_decode=false skia_use_libwebp_encode=false`, dependencyRoot+"/ms/Windows Kits/10", dependencyRoot, combined)
	return identity.Inputs{
		Task: "fixture.windows.skia", Role: "linux-x86_64",
		Arguments: []string{flags, dependencyOutput, dependencyCompilerEnv},
		Outputs:   []string{"skia.lib", "skcms.lib", "dawn_combined.lib", "gen/third_party/dawn/include"},
		Consumed:  map[string]string{"skia": windowsSkiaPin, "dawn": windowsDawnPin},
		Tools:     map[string]string{},
	}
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

func windowsBuild(t *testing.T, root, fixture string, combined bool) (string, string) {
	t.Helper()
	inputs := windowsSkiaInputs(combined)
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
	key := windowsGraphicsKey(t, inputs)
	t.Logf("Windows Skia dependency key %s", key)
	return root + "/skia-build-" + key, inputs.Arguments[0]
}

func TestWindowsDawnReproducibility(t *testing.T) {
	if os.Getenv("NUCLEUS_WINDOWS_NATIVE") != "1" {
		t.Skip("requires both local Windows builds")
	}
	fixture, err := filepath.Abs("testdata/windows/graphics")
	if err != nil {
		t.Fatal(err)
	}
	root := windowsRoot(t)
	single, _ := windowsBuild(t, root, fixture, false)
	combined, _ := windowsBuild(t, root, fixture, true)
	if single == combined {
		t.Fatal("expected independent output directories")
	}
	headers := func(build string) []string {
		t.Helper()
		var files []string
		err := fs.WalkDir(os.DirFS(build), "gen/third_party/dawn/include", func(name string, entry fs.DirEntry, err error) error {
			if err == nil && !entry.IsDir() {
				files = append(files, name)
			}
			return err
		})
		if err != nil {
			t.Fatal(err)
		}
		return files
	}
	files := headers(single)
	if len(files) == 0 || !slices.Equal(files, headers(combined)) {
		t.Fatal("expected identical generated Dawn header inventories")
	}
	for _, name := range append(files, "dawn_combined.lib") {
		a, err := os.ReadFile(filepath.Join(single, name))
		if err != nil {
			t.Fatal(err)
		}
		b, err := os.ReadFile(filepath.Join(combined, name))
		if err != nil {
			t.Fatal(err)
		}
		if len(a) == 0 || !bytes.Equal(a, b) || bytes.Contains(a, []byte(root)) {
			t.Fatalf("%s differs or contains a host path: %x %x", name, sha256.Sum256(a), sha256.Sum256(b))
		}
		t.Logf("%s %x", name, sha256.Sum256(a))
	}
}

func TestWindowsSkiaKeys(t *testing.T) {
	base := windowsGraphicsKey(t, windowsSkiaInputs(false))
	combined := windowsGraphicsKey(t, windowsSkiaInputs(true))
	if base == combined {
		t.Fatal("Vulkan reused the D3D12-only archive")
	}
	for _, mutate := range []func(*identity.Inputs){
		func(i *identity.Inputs) { i.Role = "other-host" },
		func(i *identity.Inputs) { i.Arguments[0] = strings.Replace(i.Arguments[0], "/MD", "/MT", 1) },
		func(i *identity.Inputs) { i.Consumed["dawn"] = "changed" },
		func(i *identity.Inputs) { i.Tools["native-tools/gn"] = "changed" },
	} {
		inputs := windowsSkiaInputs(false)
		mutate(&inputs)
		if windowsGraphicsKey(t, inputs) == base {
			t.Fatal("dependency change reused the original build")
		}
	}
	if windowsGraphicsKey(t, windowsSkiaInputs(false)) != base {
		t.Fatal("switching back lost the original build")
	}
}
