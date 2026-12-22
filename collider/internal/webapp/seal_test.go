package webapp

import (
	"bytes"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/nucleusbuild"
)

func TestWebArchiveSelection(t *testing.T) {
	if runtime.GOOS != "linux" || runtime.GOARCH != "amd64" {
		t.Skip("browser build host")
	}
	root := t.TempDir()
	project := filepath.Join(root, "client")
	checkout := filepath.Join(project, ".build", "checkouts", "nucleus-sdk")
	write := func(path string, data []byte) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, data, 0644); err != nil {
			t.Fatal(err)
		}
	}
	read := func(path string) []byte {
		t.Helper()
		data, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		return data
	}
	tree := filepath.Join(root, "web.tar")
	version := "0.0.1"
	// The external case runs the same installation with the actual compiler.
	if artifact := os.Getenv("NUCLEUS_WEB_TREE"); artifact != "" {
		tree = artifact
		pin, err := nucleusbuild.Selection("../../../integration-tests/web-client")
		if err != nil {
			t.Fatal(err)
		}
		version = pin.Version
		for _, name := range []string{"Package.swift", "Sources"} {
			if err := stage(filepath.Join("../../../integration-tests/web-client", name), filepath.Join(project, name)); err != nil {
				t.Fatal(err)
			}
		}
	} else {
		input := filepath.Join(root, "input")
		write(filepath.Join(input, "build.py"), []byte(`import pathlib,sys
args = dict(zip(sys.argv[1::2], sys.argv[2::2]))
site = pathlib.Path(args["--output"])
site.mkdir()
(site/"index.html").write_text(args["--sdk-version"]+"@"+args["--sdk-revision"])
`))
		if err := archive.Write(input, tree); err != nil {
			t.Fatal(err)
		}
	}
	outputs, err := seal(root, tree)
	if err != nil {
		t.Fatal(err)
	}
	other, err := seal(t.TempDir(), tree)
	if err != nil || !bytes.Equal(read(outputs["descriptor"]), read(other["descriptor"])) {
		t.Fatal("unstable browser archive", err)
	}
	descriptor := filepath.Join(checkout, "NucleusWeb.json")
	write(descriptor, read(outputs["descriptor"]))
	git := func(args ...string) string {
		t.Helper()
		cmd := exec.CommandContext(t.Context(), "git", args...)
		cmd.Dir = checkout
		data, err := cmd.CombinedOutput()
		if err != nil {
			t.Fatalf("%v: %s", err, data)
		}
		return strings.TrimSpace(string(data))
	}
	git("init", "-q")
	git("add", "NucleusWeb.json")
	git("-c", "user.name=client", "-c", "user.email=client@example.org", "commit", "--no-gpg-sign", "-qm", "SDK")
	revision := git("rev-parse", "HEAD")
	write(descriptor, []byte("modified checkout"))
	lock, err := json.Marshal(map[string]any{"pins": []any{map[string]any{
		"identity": "nucleus-sdk", "kind": "remoteSourceControl", "location": "https://github.com/nucleus-os/nucleus-sdk",
		"state": map[string]string{"version": version, "revision": revision},
	}}})
	if err != nil {
		t.Fatal(err)
	}
	write(filepath.Join(project, "Package.resolved"), lock)
	if _, err := nucleusbuild.BuildWeb(t.Context(), project, "bad", tree); err == nil || !strings.Contains(err.Error(), "checksum") {
		t.Fatalf("substituted archive: %v", err)
	}
	if _, err := os.Stat(filepath.Join(project, "bad")); !os.IsNotExist(err) {
		t.Fatal("substituted archive executed")
	}
	result, err := nucleusbuild.BuildWeb(t.Context(), project, "site", outputs["archive"])
	if err != nil {
		t.Fatal(err)
	}
	html := read(filepath.Join(result.Site, "index.html"))
	if result.Revision != revision || result.SDK != version || len(html) == 0 || os.Getenv("NUCLEUS_WEB_TREE") == "" && string(html) != version+"@"+revision {
		t.Fatal("wrong SDK selection")
	}
}
