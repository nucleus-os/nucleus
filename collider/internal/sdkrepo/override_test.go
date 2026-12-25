package sdkrepo

import (
	"path/filepath"
	"strings"
	"testing"
	"unicode/utf16"

	"github.com/nucleus-os/nucleus/collider/internal/sdkformat"
)

func TestWindowsWorkspace(t *testing.T) {
	// SwiftPM 6.4 creates a lock under TEMP from the artifact's full
	// sanitized pathname. Use the hosted Windows account's two paths.
	lock := func(project, selection string) string {
		dir, name := WindowsWorkspace(`C:\Users\runneradmin\AppData\Local`, project, selection)
		asset := sdkformat.DownloadURL("NucleusWindows.xcframework.zip")
		path := filepath.Join(dir, name, "cache", "artifacts", outsideIdentifier.ReplaceAllString(asset, "_"))
		return `C:\Users\RUNNER~1\AppData\Local\Temp\` + outsideIdentifier.ReplaceAllString(path, "_") + ".lock"
	}
	project, selection := strings.Repeat("a", 64), strings.Repeat("b", 64)
	got := lock(project, selection)
	if n := len(utf16.Encode([]rune(got))); n >= 260 {
		t.Fatalf("SwiftPM lock exceeds MAX_PATH at %d: %s", n, got)
	}
	if got != lock(project, selection) || strings.EqualFold(got, lock(project[:63]+"c", selection)) ||
		strings.EqualFold(got, lock(project, selection[:63]+"c")) {
		t.Fatal("cache must be stable and private to the full project and candidate identities")
	}
}
