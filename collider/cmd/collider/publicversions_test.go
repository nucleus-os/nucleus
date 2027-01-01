package main

import (
	"bytes"
	"compress/gzip"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/catalog"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/release"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
)

// Each platform is compared with the newest version that carries it, so a
// version that left one out hides no break from the clients that skip it.
func TestEachPlatformFollowsTheLastVersionThatCarriedIt(t *testing.T) {
	ctx, root := t.Context(), t.TempDir()
	work, repository := filepath.Join(root, "work"), filepath.Join(root, "public.git")
	git := func(args ...string) {
		t.Helper()
		// The user's settings do not reach the test. A file system monitor
		// would outlive it.
		command := exec.CommandContext(ctx, "git", append([]string{"-C", work, "-c", "user.name=t", "-c", "user.email=t@example.com",
			"-c", "commit.gpgSign=false", "-c", "tag.gpgSign=false", "-c", "core.fsmonitor=false"}, args...)...)
		if out, err := command.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v: %s", args, err, out)
		}
	}
	// A platform's witness and, for one SwiftPM builds for, its interfaces,
	// which name the text they were written with.
	stage := func(directory string, platforms map[string]string) {
		t.Helper()
		for _, platform := range catalog.Platforms {
			text, carried := platforms[platform.Name]
			if !carried {
				continue
			}
			files := []string{platform.Witness()}
			if !platform.Installed() {
				files = []string{"abi/" + release.ContractFile(platform.Target, "api"), "abi/" + release.ContractFile(platform.Target, "abi")}
			}
			var data bytes.Buffer
			writer := gzip.NewWriter(&data)
			if _, err := writer.Write([]byte(`{"ABIRoot":{"children":[{"kind":"Import","moduleName":"Shapes"}]},"text":"` + text + `"}`)); err != nil {
				t.Fatal(err)
			}
			if err := writer.Close(); err != nil {
				t.Fatal(err)
			}
			for _, file := range files {
				path := filepath.Join(directory, file)
				if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(path, data.Bytes(), 0644); err != nil {
					t.Fatal(err)
				}
			}
		}
	}
	if err := os.Mkdir(work, 0755); err != nil {
		t.Fatal(err)
	}
	git("init", "--quiet")
	past := &history{repository: repository}
	publish := func(version string, platforms map[string]string) {
		t.Helper()
		for _, entry := range []string{"abi", "BitmeadowAndroid.json", "BitmeadowWeb.json"} {
			if err := os.RemoveAll(filepath.Join(work, entry)); err != nil {
				t.Fatal(err)
			}
		}
		stage(work, platforms)
		git("add", "--all")
		git("commit", "--quiet", "--allow-empty", "-m", version)
		git("tag", version)
		past.versions = append(past.versions, version)
	}
	every := map[string]string{"macos": "one", "linux": "one", "android": "one", "web": "one"}
	publish("0.0.2", every)
	publish("0.0.3", map[string]string{"linux": "two", "windows": "two", "android": "two", "web": "two"})
	if out, err := exec.CommandContext(ctx, "git", "clone", "--quiet", "--bare", work, repository).CombinedOutput(); err != nil {
		t.Fatalf("%v: %s", err, out)
	}

	omissions := []sdkformat.Omission{{Platform: "macOS"}, {Platform: "Windows"}}
	if err := past.tell(ctx, omissions); err != nil || omissions[0].Newest != "0.0.2" || omissions[1].Newest != "0.0.3" {
		t.Errorf("the platforms were last carried by %+v: %v", omissions, err)
	}

	// The digester reports one removal for whatever it is asked to compare,
	// and nothing asks it about interfaces that did not change.
	digester, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv(standIn, "digester")
	for name, trial := range map[string]struct {
		candidate map[string]string
		want      []string
	}{
		"nothing changes": {map[string]string{"macos": "one", "linux": "two", "windows": "two", "android": "two", "web": "two"}, nil},
		"macOS returns changed": {map[string]string{"macos": "three", "linux": "two", "windows": "two", "android": "two", "web": "two"},
			[]string{"func area() has been removed since 0.0.2, the last version for macOS"}},
		"macOS stays out": {map[string]string{"linux": "two", "windows": "two", "android": "two", "web": "two"}, nil},
		"Windows and Web are dropped": {map[string]string{"macos": "one", "linux": "two", "android": "two"},
			[]string{"Windows is left out", "Web is left out"}},
		"Linux changes": {map[string]string{"macos": "one", "linux": "three", "windows": "two", "android": "two", "web": "two"},
			[]string{"func area() has been removed on linux-x86_64"}},
	} {
		candidate := filepath.Join(root, strings.ReplaceAll(name, " ", "-"))
		stage(candidate, trial.candidate)
		got, err := past.breaks(ctx, digester, candidate, t.TempDir())
		if err != nil || !slices.Equal(got, trial.want) {
			t.Errorf("%s: %v breaks %q, %v, want %q", name, slices.Sorted(maps.Keys(trial.candidate)), got, err, trial.want)
		}
	}
}
