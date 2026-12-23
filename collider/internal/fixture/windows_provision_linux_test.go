package fixture

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/cache"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/product"
	"github.com/nucleus-os/nucleus/collider/internal/windispatch"
	"github.com/nucleus-os/nucleus/collider/internal/winprovision"
)

const (
	windowsSwiftTag    = "swift-" + windispatch.SwiftVersion + "-RELEASE"
	windowsSwiftSource = "swift-" + windowsSwiftTag
)

func windowsRoot(t *testing.T) string {
	t.Helper()
	path, err := filepath.Abs("../../../.nucleus/windows-cross")
	if err != nil {
		t.Fatal(err)
	}
	return path
}

// Resolve through the same planner as collider build. Retain the extracted
// tree for the lifetime of its consumer, including the Swift CMake build.
func windowsDispatch(t *testing.T, name string) string {
	t.Helper()
	workspace, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	repo, err := product.OpenRepository("ghcr.io/nucleus-os/products", nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	verifier, err := product.NewVerifier("")
	if err != nil {
		t.Fatal(err)
	}
	session, err := plan.Run(t.Context(), plan.Options{
		Workspace: workspace, Log: os.Stderr, Repository: repo, Verifier: verifier,
	}, windispatch.Tasks(), []string{name})
	if session != nil {
		t.Cleanup(func() {
			if err := session.Close(); err != nil {
				t.Error(err)
			}
		})
	}
	if err != nil {
		t.Fatal(err)
	}
	tree, err := session.Env().Tree(t.Context(), name)
	if err != nil {
		t.Fatal(err)
	}
	return tree
}

func TestWindowsProvisionVersion(t *testing.T) {
	if winprovision.SwiftVersion != windispatch.SwiftVersion {
		t.Fatal("Windows installer and runtime source versions differ")
	}
}

// Provision only in this checkout. The SDK and runtime never enter a published product.
func TestWindowsProvision(t *testing.T) {
	if os.Getenv("NUCLEUS_WINDOWS_PROVISION") != "1" {
		t.Skip("local Windows SDK provisioning")
	}
	root := windowsRoot(t)
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	must(os.MkdirAll(filepath.Dir(root), 0700))
	if _, err := os.Stat(root); err == nil {
		for _, path := range []string{"sdk/usr/lib/swift/windows/x86_64/swiftrtT.obj", "crt/Include/10.0.26100.0/ucrt/corecrt_math.h", "ms/VC/Tools/MSVC/14.44.17.14/include/module.modulemap", "dxc-1.10.2611/bin/dxv", windowsSwiftSource + "/Runtimes/Resync.cmake"} {
			_, err := os.Stat(filepath.Join(root, path))
			must(err)
		}
		t.Log("using previously staged SDK and runtime sources", root)
		return
	} else if !os.IsNotExist(err) {
		t.Fatal(err)
	}
	dir, err := os.MkdirTemp(filepath.Dir(root), ".windows-stage-")
	must(err)
	defer os.RemoveAll(dir)
	run := func(tool string, args ...string) string {
		t.Helper()
		cmd := exec.CommandContext(t.Context(), tool, args...)
		cmd.Dir = dir
		cmd.Env = append(os.Environ(), "LD_LIBRARY_PATH="+dir+"/tools/usr/lib/x86_64-linux-gnu")
		out, err := cmd.CombinedOutput()
		if err != nil {
			t.Fatalf("%s %v: %v\n%s", tool, args, err, out)
		}
		return string(out)
	}
	fetch := func(url, sum, name string) {
		t.Helper()
		t.Log("acquire", name)
		must(acquire.Download(t.Context(), url, strings.ToLower(sum), dir+"/"+name))
	}
	downloads, err := cache.Open(acquire.Section)
	must(err)
	must(winprovision.Stage(t.Context(), dir, downloads))
	fetch("https://codeload.github.com/swiftlang/swift/tar.gz/refs/tags/"+windowsSwiftTag, "610eac504e85cb2d4c1137ba27354f17c61178d8769d2aa37d7e6ef2f3d8a788", "swift.tar.gz")
	run("tar", "xf", "swift.tar.gz")
	patch, err := filepath.Abs("testdata/windows/games-runtime.patch")
	must(err)
	run("patch", "-d", windowsSwiftSource, "-p1", "--batch", "-i", patch)
	fetch("https://github.com/microsoft/DirectXShaderCompiler/releases/download/v1.10.2611/linux_dxc_2026_11_25.x86_x64.tar.gz", "71ee050836a94a9086dd8dfae37c7aa82e7bec55743f4601c3c38d6fb648f005", "dxc.tar.gz")
	must(os.Mkdir(dir+"/dxc-1.10.2611", 0700))
	run("tar", "xf", "dxc.tar.gz", "-C", "dxc-1.10.2611")
	must(os.Rename(dir, root))
}
