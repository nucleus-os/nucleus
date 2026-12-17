package environment

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

// pinArchives writes a checkout's toolchain inputs with one entry for each
// served archive, and returns the checkout.
func pinArchives(t *testing.T, origin string, entries map[string]upstream, served map[string]string) string {
	t.Helper()
	for name, entry := range entries {
		data, err := os.ReadFile(served[name])
		if err != nil {
			t.Fatal(err)
		}
		digest := sha256.Sum256(data)
		entry.URL, entry.SHA256 = origin+"/"+name+".zip", hex.EncodeToString(digest[:])
		entries[name] = entry
	}
	workspace := t.TempDir()
	data, err := json.Marshal(entries)
	if err != nil {
		t.Fatal(err)
	}
	writeFixture(t, filepath.Join(workspace, role.ToolchainInputs), string(data))
	return workspace
}

func writeFixture(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0644); err != nil {
		t.Fatal(err)
	}
}

func TestArchivesPlaceEachArchiveWithItsDeclaredFiles(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("XDG_CACHE_HOME", filepath.Join(home, ".cache"))
	served := map[string]string{
		"platform": writeZip(t,
			zipped{name: "android-9/android.jar", content: "platform", mode: 0644},
			zipped{name: "android-9/source.properties", content: "upstream", mode: 0644}),
		"tools": writeZip(t, zipped{name: "tools-r9/aapt", content: "#!/bin/sh\n", mode: 0755}),
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.ServeFile(w, r, served[filepath.Base(r.URL.Path[:len(r.URL.Path)-len(".zip")])])
	}))
	defer server.Close()
	ctx := context.Background()
	declared := Archives("environment.sdk", "platforms", "platform", "tools")
	run := func(files map[string]string) (string, []string, error) {
		workspace := pinArchives(t, server.URL, map[string]upstream{
			"platform": {Path: "platforms/android-9", Files: files},
			"tools":    {Path: "build-tools/9.0.0"},
		}, served)
		env := &task.Env{Workspace: workspace}
		inputs, err := declared.Inputs(ctx, env)
		if err != nil {
			t.Fatal(err)
		}
		outputs, err := declared.Run(ctx, env, t.TempDir())
		if err != nil {
			return "", inputs.Arguments, err
		}
		tree := filepath.Join(t.TempDir(), "tree")
		if err := archive.Extract(outputs["tree"], tree); err != nil {
			t.Fatal(err)
		}
		return tree, inputs.Arguments, nil
	}

	tree, described, err := run(map[string]string{"package.xml": "<described/>"})
	if err != nil {
		t.Fatal(err)
	}
	// Each archive's one directory is renamed to the place its entry gives,
	// and a declared file sits beside the archive's own.
	for path, content := range map[string]string{
		"platforms/android-9/android.jar":       "platform",
		"platforms/android-9/source.properties": "upstream",
		"platforms/android-9/package.xml":       "<described/>",
		"build-tools/9.0.0/aapt":                "#!/bin/sh\n",
	} {
		if data, err := os.ReadFile(filepath.Join(tree, path)); err != nil || string(data) != content {
			t.Fatalf("%s holds %q: %v", path, data, err)
		}
	}
	if info, err := os.Stat(filepath.Join(tree, "build-tools/9.0.0/aapt")); err != nil || info.Mode().Perm()&0111 == 0 {
		t.Fatalf("the tool lost its executable bit: %v", err)
	}

	// The tree's key follows what a declared file says.
	if _, other, err := run(map[string]string{"package.xml": "<described differently/>"}); err != nil || slices.Equal(described, other) {
		t.Fatalf("a changed declared file kept the key's arguments: %v", err)
	}
	// A declaration never replaces a file the archive holds.
	if _, _, err := run(map[string]string{"source.properties": "replaced"}); err == nil {
		t.Fatal("a declared file replaced the archive's own")
	}
}
