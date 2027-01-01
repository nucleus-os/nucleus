package fixture

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/windispatch"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/winprovision"
)

func windowsRoot(t *testing.T) string {
	t.Helper()
	path, err := filepath.Abs("../../../.bitmeadow/windows-cross")
	if err != nil {
		t.Fatal(err)
	}
	return path
}

// Resolve through the same planner as collider build. Retain the extracted
// tree for the lifetime of its consumer.
func windowsDispatch(t *testing.T) string {
	t.Helper()
	workspace, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	repo, err := product.OpenRepository("ghcr.io/bitmeadowhq/products", nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	verifier, err := product.NewVerifier("")
	if err != nil {
		t.Fatal(err)
	}
	session, err := plan.Run(t.Context(), plan.Options{
		Workspace: workspace, Log: os.Stderr, Repository: repo, Verifier: verifier,
	}, []task.Task{windispatch.Task()}, []string{windispatch.Desktop})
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
	tree, err := session.Env().Tree(t.Context(), windispatch.Desktop)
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
	if os.Getenv("BITMEADOW_WINDOWS_PROVISION") != "1" {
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
		for _, path := range []string{"sdk/usr/lib/swift/windows/x86_64/swiftrtT.obj", "crt/Include/10.0.26100.0/ucrt/corecrt_math.h", "ms/VC/Tools/MSVC/14.44.17.14/include/module.modulemap"} {
			_, err := os.Stat(filepath.Join(root, path))
			must(err)
		}
		t.Log("using previously staged SDK", root)
		return
	} else if !os.IsNotExist(err) {
		t.Fatal(err)
	}
	dir, err := os.MkdirTemp(filepath.Dir(root), ".windows-stage-")
	must(err)
	defer os.RemoveAll(dir)
	downloads, err := cache.Open(acquire.Section)
	must(err)
	must(winprovision.Stage(t.Context(), dir, downloads))
	must(os.Rename(dir, root))
}
