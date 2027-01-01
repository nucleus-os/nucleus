//go:build amd64

package winprovision

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/winlayout"
)

func isolated(t *testing.T) string {
	t.Helper()
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("XDG_CACHE_HOME", filepath.Join(home, "cache"))
	for _, name := range []string{"XWIN_ACCEPT_LICENSE", "BITMEADOW_WINDOWS_ROOT", "BITMEADOW_PROTON_ROOT"} {
		t.Setenv(name, "")
	}
	return filepath.Join(home, "cache", "bitmeadow-windows")
}

func TestInspectAndConsent(t *testing.T) {
	base := isolated(t)
	for _, resolve := range []func(context.Context, bool) (string, error){Tools, Runner} {
		if _, err := resolve(t.Context(), false); err == nil || !strings.Contains(err.Error(), setup) {
			t.Fatalf("missing setup guidance: %v", err)
		}
	}
	if _, err := Tools(t.Context(), true); err == nil || !strings.Contains(err.Error(), "XWIN_ACCEPT_LICENSE=1") {
		t.Fatalf("missing license check: %v", err)
	}
	if _, err := os.Stat(base); !os.IsNotExist(err) {
		t.Fatalf("inspection created cache: %v", err)
	}
}

func put(t *testing.T, path string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte("fixture"), 0600); err != nil {
		t.Fatal(err)
	}
}

func TestReuseToolsWithoutConsentAndRejectDamage(t *testing.T) {
	root := filepath.Join(isolated(t), "toolchains", toolsKey)
	layout := winlayout.Cross(root)
	for _, path := range append(layout.Headers(), layout.Libraries()...) {
		if err := os.MkdirAll(path, 0700); err != nil {
			t.Fatal(err)
		}
	}
	put(t, layout.Resources+"/windows/x86_64/swiftrtT.obj")
	put(t, layout.Toolset+"/include/module.modulemap")
	put(t, layout.Kit+"/Include/"+winlayout.Kit+"/ucrt/corecrt_math.h")
	put(t, layout.Kit+"/Lib/"+winlayout.Kit+"/um/x64/kernel32.lib")
	dll := root + "/runtime/swiftCore.dll"
	put(t, dll)
	if got, err := Tools(t.Context(), true); err != nil || got != root {
		t.Fatalf("reuse %s: %v", got, err)
	}
	if err := os.Truncate(dll, 0); err != nil {
		t.Fatal(err)
	}
	if _, err := Tools(t.Context(), false); err == nil || !strings.Contains(err.Error(), "swiftCore.dll") {
		t.Fatalf("damaged runtime: %v", err)
	}
	if _, err := Tools(t.Context(), true); err == nil || !strings.Contains(err.Error(), "XWIN_ACCEPT_LICENSE") {
		t.Fatalf("unlicensed repair: %v", err)
	}
	if _, err := os.Stat(dll); err != nil {
		t.Fatal(err)
	}
}

func TestExplicitRootsNeverProvisioned(t *testing.T) {
	base := isolated(t)
	for _, path := range []string{"relative", filepath.Join(t.TempDir(), "missing")} {
		t.Setenv("BITMEADOW_WINDOWS_ROOT", path)
		t.Setenv("BITMEADOW_PROTON_ROOT", path)
		for _, resolve := range []func(context.Context, bool) (string, error){Tools, Runner} {
			if _, err := resolve(t.Context(), true); err == nil || strings.Contains(err.Error(), setup) || strings.Contains(err.Error(), "XWIN_ACCEPT_LICENSE") {
				t.Fatalf("ignored override %q: %v", path, err)
			}
		}
	}
	if _, err := os.Stat(base); !os.IsNotExist(err) {
		t.Fatalf("override wrote cache: %v", err)
	}
}

func TestDamagedRunner(t *testing.T) {
	base := isolated(t)
	root := filepath.Join(base, "proton", runnerVersion)
	put(t, filepath.Join(root, "proton"))
	if _, err := Runner(t.Context(), false); err == nil || !strings.Contains(err.Error(), "unexpected Proton tree") {
		t.Fatalf("accepted damaged runner: %v", err)
	}
}
