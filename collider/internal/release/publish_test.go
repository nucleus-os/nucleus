package release

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
)

func TestPublication(t *testing.T) {
	root := t.TempDir()
	repo := filepath.Join(root, "remote.git")
	git := func(args ...string) string {
		t.Helper()
		output, err := exec.CommandContext(t.Context(), "git", append([]string{"--git-dir", repo}, args...)...).CombinedOutput()
		if err != nil {
			t.Fatalf("%v: %s", err, output)
		}
		return strings.TrimSpace(string(output))
	}
	git("init", "--bare", "--initial-branch=main")
	write := func(path, data string) {
		t.Helper()
		path = filepath.Join(root, path)
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(data), 0644); err != nil {
			t.Fatal(err)
		}
	}
	write("site/documentation/index.html", "/VERSION/")
	site := filepath.Join(root, "site.tar")
	if err := archive.Write(filepath.Join(root, "site"), site); err != nil {
		t.Fatal(err)
	}
	if err := compress(site, filepath.Join(root, DocsAsset)); err != nil {
		t.Fatal(err)
	}
	write("package/Package.swift", "first")
	write("package/.hidden", "keep")
	record := Record{Repository: sdk.Repository, DocsVersionPlaceholder: "VERSION", PackageEntries: []string{"Package.swift", ".hidden"}}
	for _, platform := range []sdk.Platform{sdk.MacOS, sdk.Linux} {
		name := platform.Asset()
		write(name, name)
		sum, err := sdk.SHA256File(filepath.Join(root, name))
		if err != nil {
			t.Fatal(err)
		}
		record.Assets = append(record.Assets, Asset{name, platform.AssetTag(sum), sum})
	}
	data, err := json.Marshal(record)
	if err != nil {
		t.Fatal(err)
	}
	write(RecordFile, string(data))
	t.Setenv("GITHUB_OUTPUT", "")
	t.Setenv("GITHUB_STEP_SUMMARY", "")
	publish := func(failure string) {
		t.Helper()
		cmd := exec.CommandContext(t.Context(), "python3", "-I", "../../../tools/publish-nucleus-sdk.py", root, "--revision", strings.Repeat("a", 40), "--skip-releases", "--remote", repo)
		out, err := cmd.CombinedOutput()
		if (err == nil) != (failure == "") || !strings.Contains(string(out), failure) {
			t.Fatalf("%v: %s", err, out)
		}
	}
	publish("")
	before := git("show-ref")
	publish("")
	if git("show-ref") != before || git("show", "0.1.0:.hidden") != "keep" {
		t.Fatal("retry changed publication")
	}
	write("package/Package.swift", "second")
	write(sdk.Linux.Asset(), "bad")
	publish("does not match release.json")
	if git("show-ref") != before {
		t.Fatal("damaged asset advanced remote")
	}
	write(sdk.Linux.Asset(), sdk.Linux.Asset())
	publish("")
	if git("show", "0.2.0:Package.swift") != "second" {
		t.Fatal("version did not advance")
	}
	for _, tag := range []string{"0.1.0", "0.2.0"} {
		if git("show", "gh-pages:"+tag+"/documentation/index.html") != "/"+tag+"/" {
			t.Fatal("bad site", tag)
		}
	}
}
