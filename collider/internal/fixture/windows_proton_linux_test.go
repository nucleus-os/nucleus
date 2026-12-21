package fixture

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/winproton"
)

func leaseProton(t *testing.T, source string) string {
	t.Helper()
	workspace, err := filepath.Abs("../../..")
	if err != nil {
		t.Fatal(err)
	}
	lease, err := winproton.Use(t.Context(), winproton.Store(workspace), winproton.Tree, source)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(lease.Release)
	version, err := os.ReadFile(filepath.Join(lease.Path, "version"))
	if err != nil {
		t.Fatal(err)
	}
	t.Logf("Proton %s tree %s", strings.TrimSpace(string(version)), winproton.Tree)
	return lease.Path
}

func TestWindowsProton(t *testing.T) {
	source := os.Getenv("NUCLEUS_WINDOWS_PROTON_SOURCE")
	if source == "" {
		t.Skip("optional Windows runner import")
	}
	leaseProton(t, source)
}

// Run the original failures independently of any SDK or compiler changes.
func TestWindowsSchedulingReplay(t *testing.T) {
	if os.Getenv("NUCLEUS_WINDOWS_SCHEDULING_REPLAY") != "1" {
		t.Skip("optional replay of preserved scheduling binaries")
	}
	root := windowsRoot(t)
	for _, probe := range []struct{ name, digest, marker string }{
		{"Scheduling", "026c6e151163c9f92cb987cbb103c651267be03e67874b684b04444dff8d8a45", "Cancellation completed"},
		{"DispatchPort", "be5a2b626c6f9550b69f235d85530d713f30076e0772c2ce14aaca6de803b0d0", "Async control completed"},
	} {
		t.Run(probe.name, func(t *testing.T) {
			exe := filepath.Join(root, "scheduling", probe.name, "static.exe")
			if digest := windowsFileDigest(t, exe); digest != probe.digest {
				t.Fatalf("unexpected %s SHA-256 %s", probe.name, digest)
			}
			t.Logf("PE SHA-256 %s", probe.digest)
			runProton(t, exe, root+"/runtime", 0, probe.marker)
		})
	}
}
