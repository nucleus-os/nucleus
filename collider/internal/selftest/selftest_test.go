package selftest

import (
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
)

// checkout is a repository with a Collider of a few packages, beside every
// package and path the selection declares something for.
type checkout struct {
	t    *testing.T
	root string
}

func (c checkout) write(path, text string) {
	c.t.Helper()
	file := filepath.Join(c.root, filepath.FromSlash(path))
	if err := os.MkdirAll(filepath.Dir(file), 0o755); err != nil {
		c.t.Fatal(err)
	}
	if err := os.WriteFile(file, []byte(text), 0o644); err != nil {
		c.t.Fatal(err)
	}
}

func (c checkout) git(args ...string) {
	c.t.Helper()
	command := exec.CommandContext(c.t.Context(), "git", append([]string{"-C", c.root, "-c", "user.name=test", "-c", "user.email=test@example.invalid",
		"-c", "core.autocrlf=false"}, args...)...)
	if output, err := command.CombinedOutput(); err != nil {
		c.t.Fatalf("git %s: %v\n%s", strings.Join(args, " "), err, output)
	}
}

func (c checkout) keys(host string) map[string]string {
	c.t.Helper()
	keys, err := Keys(c.t.Context(), c.root, host)
	if err != nil {
		c.t.Fatal(err)
	}
	return keys
}

func newCheckout(t *testing.T) checkout {
	t.Helper()
	c := checkout{t, t.TempDir()}
	for _, path := range harness {
		if path == "collider/toolchain" || strings.HasPrefix(path, ".github/actions/") {
			path += "/declared"
		}
		c.write(path, "first\n")
	}
	plain := "package here\n\nfunc Here() {}\n"
	for _, name := range []string{"cmd/collider", "cmd/bitmeadow", "cmd/bitmeadowpackage", "internal/framework", "internal/bitmeadowinstall", "internal/release"} {
		c.write("collider/"+name+"/here.go", plain)
	}
	c.write(".agents/skills/collider/SKILL.md", "first\n")
	c.write("tools/publish-bitmeadow-cli.py", "first\n")
	c.write("tools/publish-bitmeadow-sdk.py", "first\n")
	c.write("frameworks/Value.swift", "let value = 1\n")

	const module = "github.com/bitmeadowhq/bitmeadow/collider/"
	asks := "package here\n\nimport (\n\t\"runtime\"\n\t\"testing\"\n)\n\nfunc TestHere(t *testing.T) { t.Log(runtime.GOOS) }\n"
	// These ask which system they run on.
	c.write("collider/cmd/collider/here_test.go", asks)
	c.write("collider/internal/bitmeadowinstall/here_test.go", asks)
	// base is the same everywhere, and files is built apart on Windows.
	c.write("collider/internal/base/base.go", plain)
	c.write("collider/internal/base/embedded.txt", "first\n")
	c.write("collider/internal/base/testdata/case", "first\n")
	c.write("collider/internal/base/base_test.go", "package here\n\nimport \"testing\"\n\nfunc TestBase(*testing.T) {}\n")
	c.write("collider/internal/files/files.go", "package here\n\nimport _ \""+module+"internal/base\"\n")
	c.write("collider/internal/files/files_windows.go", plain)
	c.write("collider/internal/files/files_unix.go", "//go:build unix\n\n"+plain)
	c.write("collider/internal/files/files_test.go", "package here\n\nimport \"testing\"\n\nfunc TestFiles(*testing.T) {}\n")
	c.write("collider/internal/files/testdata/case", "first\n")
	// helper is imported by a test alone.
	c.write("collider/internal/helper/helper.go", plain)
	c.write("collider/internal/signals/signals.go", plain)
	c.write("collider/internal/signals/signals_unix_test.go",
		"//go:build unix\n\npackage here\n\nimport (\n\t_ \""+module+"internal/helper\"\n\t\"testing\"\n)\n\nfunc TestSignals(*testing.T) {}\n")
	c.git("init", "--quiet")
	c.git("add", "--all")
	c.git("commit", "--quiet", "--message", "first")
	return c
}

// A package runs again on a system exactly when something its tests are
// built from or read there has changed since they passed.
func TestAChangeReachesTheTestsThatReadIt(t *testing.T) {
	t.Parallel()
	const (
		collider, install, files, signals = "cmd/collider", "internal/bitmeadowinstall", "internal/files", "internal/signals"
	)
	// Windows builds no test of signals, so it has none to run.
	every, everyWindows := []string{collider, install, files, signals}, []string{collider, install, files}
	for _, test := range []struct {
		change       string
		mac, windows []string
	}{
		{"frameworks/Value.swift", nil, nil},
		{"tools/publish-bitmeadow-sdk.py", nil, nil},
		{"collider/go.sum", every, everyWindows},
		{"collider/toolchain/declared", every, everyWindows},
		{".github/actions/collider-check/declared", every, everyWindows},
		{".github/workflows/ci.yml", every, everyWindows},
		{"collider/internal/signals/signals.go", []string{signals}, nil},
		{".agents/skills/collider/SKILL.md", []string{collider}, []string{collider}},
		{"collider/internal/base/base.go", []string{files}, []string{files}},
		{"collider/internal/base/embedded.txt", []string{files}, []string{files}},
		{"collider/internal/base/base_test.go", nil, nil},
		{"collider/internal/base/testdata/case", nil, nil},
		{"collider/internal/files/testdata/case", []string{files}, []string{files}},
		{"collider/internal/files/files_test.go", []string{files}, []string{files}},
		{"collider/internal/files/files_windows.go", nil, []string{files}},
		{"collider/internal/files/files_unix.go", []string{files}, nil},
		{"collider/internal/helper/helper.go", []string{signals}, nil},
		{"collider/cmd/bitmeadow/here.go", []string{install}, []string{install}},
	} {
		t.Run(test.change, func(t *testing.T) {
			t.Parallel()
			c := newCheckout(t)
			mac, windows := c.keys(role.MacOS), c.keys(role.Windows)
			if again := c.keys(role.MacOS); len(Outstanding(again, mac)) != 0 {
				t.Fatalf("an unchanged checkout runs %v again", Outstanding(again, mac))
			}
			if !slices.Equal(Outstanding(mac, nil), every) || !slices.Equal(Outstanding(windows, nil), everyWindows) {
				t.Fatalf("with nothing recorded the Mac runs %v and Windows %v, want %v and %v", Outstanding(mac, nil), Outstanding(windows, nil), every, everyWindows)
			}
			before, err := os.ReadFile(filepath.Join(c.root, filepath.FromSlash(test.change)))
			if err != nil {
				t.Fatal(err)
			}
			comment := "\n"
			if strings.HasSuffix(test.change, ".go") {
				comment = "\n// Changed.\n"
			}
			c.write(test.change, string(before)+comment)
			c.git("commit", "--quiet", "--all", "--message", "changed")
			if got := Outstanding(c.keys(role.MacOS), mac); !slices.Equal(got, append([]string{}, test.mac...)) {
				t.Errorf("the Mac runs %v, want %v", got, test.mac)
			}
			if got := Outstanding(c.keys(role.Windows), windows); !slices.Equal(got, append([]string{}, test.windows...)) {
				t.Errorf("Windows runs %v, want %v", got, test.windows)
			}
		})
	}
}

// One system's keys never stand for another's.
func TestSystemsShareNoKey(t *testing.T) {
	c := newCheckout(t)
	mac, windows := c.keys(role.MacOS), c.keys(role.Windows)
	for name, key := range mac {
		if windows[name] == key {
			t.Errorf("%s has one key on both systems", name)
		}
	}
	if _, err := Keys(t.Context(), c.root, role.Linux); err == nil {
		t.Error("Linux runs every test, and a selection was made for it")
	}
}
