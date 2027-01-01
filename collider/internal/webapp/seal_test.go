package webapp

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowbuild"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkfixture"
)

func TestWebArchiveSelection(t *testing.T) {
	if runtime.GOOS != "linux" || runtime.GOARCH != "amd64" {
		t.Skip("browser build host")
	}
	root := t.TempDir()
	project := filepath.Join(root, "client")
	checkout := filepath.Join(project, ".build", "checkouts", "bitmeadow-sdk")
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
	version := sdkfixture.Version
	write(filepath.Join(project, "Package.swift"), []byte(manifest))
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
	outputs, err := seal(root, tree)
	if err != nil {
		t.Fatal(err)
	}
	other, err := seal(t.TempDir(), tree)
	if err != nil || !bytes.Equal(read(outputs["descriptor"]), read(other["descriptor"])) {
		t.Fatal("unstable browser archive", err)
	}
	descriptor := filepath.Join(checkout, "BitmeadowWeb.json")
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
	git("add", "BitmeadowWeb.json")
	git("-c", "user.name=client", "-c", "user.email=client@example.org", "commit", "--no-gpg-sign", "-qm", "SDK")
	revision := git("rev-parse", "HEAD")
	write(descriptor, []byte("modified checkout"))
	if err := sdkfixture.Lock(project, version, revision); err != nil {
		t.Fatal(err)
	}
	if _, err := bitmeadowbuild.BuildWeb(t.Context(), project, "bad", tree); err == nil || !strings.Contains(err.Error(), "checksum") {
		t.Fatalf("substituted archive: %v", err)
	}
	if _, err := os.Stat(filepath.Join(project, "bad")); !os.IsNotExist(err) {
		t.Fatal("substituted archive executed")
	}
	result, err := bitmeadowbuild.BuildWeb(t.Context(), project, "site", outputs["archive"])
	if err != nil {
		t.Fatal(err)
	}
	html := read(filepath.Join(result.Site, "index.html"))
	if result.Revision != revision || result.SDK != version || string(html) != version+"@"+revision {
		t.Fatal("wrong SDK selection")
	}
}
