package npm

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"crypto/sha512"
	"encoding/base64"
	"encoding/hex"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func integrity(content string) string {
	sum := sha512.Sum512([]byte(content))
	return "sha512-" + base64.StdEncoding.EncodeToString(sum[:])
}

// lockfile is a Bun lockfile as Bun writes one, trailing commas included.
// tool requires helper 2, and the root holds helper 1, so tool's own
// node_modules holds the version it requires.
func lockfile(t *testing.T) Lock {
	t.Helper()
	text := `{
  "lockfileVersion": 1,
  "workspaces": { "": { "name": "root", }, },
  "packages": {
    "tool": ["tool@1.0.0", "", { "dependencies": { "helper": "^2.0.0", "@scope/types": "*" } }, "` + integrity("tool") + `"],
    "helper": ["helper@1.4.0", "", {}, "` + integrity("helper1") + `"],
    "tool/helper": ["helper@2.1.0", "", { "dependencies": { "leaf": "1.0.0" } }, "` + integrity("helper2") + `"],
    "@scope/types": ["@scope/types@3.0.0", "", {}, "` + integrity("types") + `"],
    "leaf": ["leaf@1.0.0", "", {}, "` + integrity("leaf, with a comma ,] inside") + `"],
    "unused": ["unused@9.0.0", "", {}, "` + integrity("unused") + `"],
    "local": ["local@workspace:packages/local"],
    "elsewhere": ["elsewhere@1.0.0", "https://example.invalid/elsewhere.tgz", {}, "` + integrity("elsewhere") + `"],
  },
}
`
	file := filepath.Join(t.TempDir(), "bun.lock")
	if err := os.WriteFile(file, []byte(text), 0644); err != nil {
		t.Fatal(err)
	}
	lock, err := ReadLock(file)
	if err != nil {
		t.Fatal(err)
	}
	return lock
}

func TestClosureHoldsEachDependencyWhereItsRequirerReadsIt(t *testing.T) {
	closure, err := lockfile(t).Closure("tool")
	if err != nil {
		t.Fatal(err)
	}
	var installed []string
	for _, pinned := range closure {
		installed = append(installed, filepath.ToSlash(pinned.Path())+" "+pinned.Name+"@"+pinned.Version)
	}
	want := []string{
		"@scope/types @scope/types@3.0.0",
		"leaf leaf@1.0.0",
		"tool tool@1.0.0",
		"tool/node_modules/helper helper@2.1.0",
	}
	if strings.Join(installed, "\n") != strings.Join(want, "\n") {
		t.Fatalf("closure installs\n%s\nwant\n%s", strings.Join(installed, "\n"), strings.Join(want, "\n"))
	}
	scoped := closure[0]
	if scoped.URL() != "https://registry.npmjs.org/@scope/types/-/types-3.0.0.tgz" {
		t.Fatalf("a scoped package's tarball is %s", scoped.URL())
	}
	sum := sha512.Sum512([]byte("types"))
	if scoped.SHA512 != hex.EncodeToString(sum[:]) {
		t.Fatalf("a package's pin is %q", scoped.SHA512)
	}
}

func TestClosureRefusesWhatNoRegistryTarballPins(t *testing.T) {
	lock := lockfile(t)
	for _, root := range []string{"absent", "local", "elsewhere"} {
		if closure, err := lock.Closure(root); err == nil {
			t.Fatalf("the closure of %s is %v", root, closure)
		}
	}
}

func TestUnpackDropsTheTarballsTopDirectoryAndStaysInside(t *testing.T) {
	var buffer bytes.Buffer
	compressed := gzip.NewWriter(&buffer)
	writer := tar.NewWriter(compressed)
	for _, member := range []struct {
		name, content string
		mode          int64
	}{
		{"package/package.json", "{}", 0644},
		{"package/bin/run", "#!/bin/sh\n", 0755},
		{"package/../../escaped", "outside", 0644},
	} {
		header := &tar.Header{Name: member.name, Mode: member.mode, Size: int64(len(member.content)), Typeflag: tar.TypeReg}
		if err := writer.WriteHeader(header); err != nil {
			t.Fatal(err)
		}
		if _, err := writer.Write([]byte(member.content)); err != nil {
			t.Fatal(err)
		}
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	if err := compressed.Close(); err != nil {
		t.Fatal(err)
	}
	parent := t.TempDir()
	tarball := filepath.Join(parent, "package.tgz")
	if err := os.WriteFile(tarball, buffer.Bytes(), 0644); err != nil {
		t.Fatal(err)
	}
	directory := filepath.Join(parent, "node_modules", "tool")
	if err := unpack(tarball, directory); err != nil {
		t.Fatal(err)
	}
	if content, err := os.ReadFile(filepath.Join(directory, "package.json")); err != nil || string(content) != "{}" {
		t.Fatalf("package.json is %q: %v", content, err)
	}
	if info, err := os.Stat(filepath.Join(directory, "bin", "run")); err != nil || info.Mode()&0111 == 0 {
		t.Fatalf("bin/run is not executable: %v", err)
	}
	for _, outside := range []string{filepath.Join(parent, "escaped"), filepath.Join(parent, "node_modules", "escaped")} {
		if _, err := os.Stat(outside); err == nil {
			t.Fatalf("a member was written outside the package, at %s", outside)
		}
	}
}
