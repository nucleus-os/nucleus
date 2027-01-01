package fixture

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/winproton"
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
	source := os.Getenv("BITMEADOW_WINDOWS_PROTON_SOURCE")
	if source == "" {
		t.Skip("optional Windows runner import")
	}
	leaseProton(t, source)
}
