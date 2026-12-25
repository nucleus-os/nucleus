package sdkrepo

import (
	"path/filepath"
	"strings"
	"testing"
)

func TestWindowsWorkspace(t *testing.T) {
	path := func(project, selection string) string {
		dir, name := WindowsWorkspace(`C:\Users\runneradmin\AppData\Local`, project, selection)
		return filepath.Join(dir, name)
	}
	project, selection := strings.Repeat("a", 64), strings.Repeat("b", 64)
	got := path(project, selection)
	if got != path(project, selection) || strings.EqualFold(got, path(project[:63]+"c", selection)) ||
		strings.EqualFold(got, path(project, selection[:63]+"c")) {
		t.Fatal("cache must be stable and private to the full project and candidate identities")
	}
}
