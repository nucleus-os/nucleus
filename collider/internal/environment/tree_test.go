package environment

import (
	"archive/tar"
	"bytes"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"

	"github.com/klauspost/compress/zstd"
)

// entry is one member of a fixture package's data archive.
type entry struct {
	name string
	// kind is a tar type flag; zero means a regular file.
	kind    byte
	content string
	link    string
	mode    int64
}

// writeDeb writes a Debian package holding the entries and returns its path.
func writeDeb(t *testing.T, name string, entries ...entry) string {
	t.Helper()
	var data bytes.Buffer
	compressed, err := zstd.NewWriter(&data)
	if err != nil {
		t.Fatal(err)
	}
	archive := tar.NewWriter(compressed)
	for _, member := range entries {
		header := &tar.Header{Name: member.name, Typeflag: member.kind, Linkname: member.link, Mode: member.mode, Size: int64(len(member.content))}
		if member.kind == 0 {
			header.Typeflag = tar.TypeReg
			if header.Mode == 0 {
				header.Mode = 0644
			}
		}
		if err := archive.WriteHeader(header); err != nil {
			t.Fatal(err)
		}
		if _, err := archive.Write([]byte(member.content)); err != nil {
			t.Fatal(err)
		}
	}
	if err := archive.Close(); err != nil {
		t.Fatal(err)
	}
	if err := compressed.Close(); err != nil {
		t.Fatal(err)
	}
	var deb bytes.Buffer
	deb.WriteString("!<arch>\n")
	member := func(name string, content []byte) {
		fmt.Fprintf(&deb, "%-16s%-12d%-6d%-6d%-8s%-10d`\n", name, 0, 0, 0, "100644", len(content))
		deb.Write(content)
		if len(content)%2 == 1 {
			deb.WriteByte('\n')
		}
	}
	member("debian-binary", []byte("2.0\n"))
	member("control.tar.zst", []byte("odd"))
	member("data.tar.zst", data.Bytes())
	path := filepath.Join(t.TempDir(), name+".deb")
	if err := os.WriteFile(path, deb.Bytes(), 0644); err != nil {
		t.Fatal(err)
	}
	return path
}

// listing describes a tree: each path with its kind, executable bit, link
// target or content.
func listing(t *testing.T, root string) string {
	t.Helper()
	var lines []string
	err := filepath.WalkDir(root, func(path string, item fs.DirEntry, err error) error {
		if err != nil || path == root {
			return err
		}
		relative, _ := filepath.Rel(root, path)
		info, err := item.Info()
		if err != nil {
			return err
		}
		switch {
		case info.Mode()&fs.ModeSymlink != 0:
			target, _ := os.Readlink(path)
			lines = append(lines, relative+" -> "+target)
		case info.IsDir():
			lines = append(lines, relative+"/")
		default:
			content, _ := os.ReadFile(path)
			lines = append(lines, fmt.Sprintf("%s %o %s", relative, info.Mode().Perm(), content))
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	slices.Sort(lines)
	return strings.Join(lines, "\n")
}

func TestAssembleHoldsWhatPackagesInstallUnderUsrAndEtc(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("a Linux host assembles the environment")
	}
	tool := writeDeb(t, "tool",
		entry{name: "./", kind: tar.TypeDir},
		entry{name: "./bin", kind: tar.TypeSymlink, link: "usr/bin"},
		entry{name: "./usr/bin/tool", content: "tool", mode: 0755},
		entry{name: "./bin/legacy", content: "legacy", mode: 0755},
		entry{name: "./usr/bin/alias", kind: tar.TypeLink, link: "./usr/bin/tool"},
		entry{name: "./usr/bin/chosen", kind: tar.TypeSymlink, link: "/etc/alternatives/chosen"},
		entry{name: "./usr/bin/shell", kind: tar.TypeSymlink, link: "/bin/legacy"},
		entry{name: "./usr/lib/x86_64-linux-gnu/libtool.so", kind: tar.TypeSymlink, link: "libtool.so.1"},
		entry{name: "./etc/tool.conf", content: "setting", mode: 0600},
		entry{name: "./var/lib/tool/state", content: "state"},
		entry{name: "./usr/share/empty/", kind: tar.TypeDir},
	)
	library := writeDeb(t, "library",
		entry{name: "./usr/lib/x86_64-linux-gnu/libtool.so.1", content: "library"},
		entry{name: "./usr/bin/tool", content: "tool", mode: 0755},
	)
	tree := Tree{
		Links: map[string]string{"etc/alternatives/chosen": "../../usr/bin/tool"},
		Files: map[string]string{"etc/passwd": "build:x:1000:1000::/home/build:/bin/sh\n"},
	}
	pins := []Pin{{Name: "library"}, {Name: "tool"}}
	archives := map[string]string{"tool": tool, "library": library}

	first := filepath.Join(t.TempDir(), "tree")
	if err := tree.Assemble(pins, archives, first); err != nil {
		t.Fatal(err)
	}
	want := strings.Join([]string{
		"etc/",
		"etc/alternatives/",
		"etc/alternatives/chosen -> ../../usr/bin/tool",
		"etc/passwd 644 build:x:1000:1000::/home/build:/bin/sh\n",
		"etc/tool.conf 644 setting",
		"usr/",
		"usr/bin/",
		"usr/bin/alias -> tool",
		"usr/bin/chosen -> ../../etc/alternatives/chosen",
		"usr/bin/legacy 755 legacy",
		"usr/bin/shell -> legacy",
		"usr/bin/tool 755 tool",
		"usr/lib/",
		"usr/lib/x86_64-linux-gnu/",
		"usr/lib/x86_64-linux-gnu/libtool.so -> libtool.so.1",
		"usr/lib/x86_64-linux-gnu/libtool.so.1 644 library",
		"usr/share/",
		"usr/share/empty/",
	}, "\n")
	if got := listing(t, first); got != want {
		t.Fatalf("the tree holds\n%s\nwant\n%s", got, want)
	}
	// The alternative's link leads to the tool through the tree alone.
	if content, err := os.ReadFile(filepath.Join(first, "usr/bin/chosen")); err != nil || string(content) != "tool" {
		t.Fatalf("usr/bin/chosen reads %q, %v", content, err)
	}

	second := filepath.Join(t.TempDir(), "tree")
	slices.Reverse(pins)
	if err := tree.Assemble(pins, archives, second); err != nil {
		t.Fatal(err)
	}
	if listing(t, second) != want {
		t.Fatal("the tree depends on the order its packages are unpacked in")
	}
}

func TestAssembleRefusesPackagesThatDisagreeOnAFile(t *testing.T) {
	one := writeDeb(t, "one", entry{name: "./usr/bin/tool", content: "one", mode: 0755})
	other := writeDeb(t, "other", entry{name: "./usr/bin/tool", content: "other", mode: 0755})
	err := Tree{}.Assemble([]Pin{{Name: "one"}, {Name: "other"}}, map[string]string{"one": one, "other": other}, filepath.Join(t.TempDir(), "tree"))
	if err == nil || !strings.Contains(err.Error(), "other.deb") || !strings.Contains(err.Error(), "usr/bin/tool") {
		t.Fatalf("assembly must name the second package and the file, got %v", err)
	}
}

func TestAssembleRefusesADeclarationAPackageInstalls(t *testing.T) {
	deb := writeDeb(t, "tool", entry{name: "./usr/bin/awk", content: "awk", mode: 0755})
	tree := Tree{Links: map[string]string{"usr/bin/awk": "mawk"}}
	err := tree.Assemble([]Pin{{Name: "tool"}}, map[string]string{"tool": deb}, filepath.Join(t.TempDir(), "tree"))
	if err == nil || !strings.Contains(err.Error(), "usr/bin/awk") {
		t.Fatalf("assembly must refuse to replace a package's file, got %v", err)
	}
	outside := Tree{Files: map[string]string{"var/lib/state": "state"}}
	if err := outside.Assemble(nil, nil, filepath.Join(t.TempDir(), "tree")); err == nil {
		t.Fatal("assembly must refuse a declared file outside usr and etc")
	}
}

func TestResolveLeavesOutThePackagesOfTheTreesBeneath(t *testing.T) {
	resolved, err := Resolve(index(t, release), map[string]Tree{
		"runtime": {Packages: []string{"shell", "libbase"}},
		"tools":   {Over: []string{"runtime"}, Packages: []string{"app"}},
	})
	if err != nil {
		t.Fatal(err)
	}
	describe := func(pins []Pin) string {
		var names []string
		for _, pin := range pins {
			names = append(names, pin.Name)
		}
		return strings.Join(names, " ")
	}
	if got := describe(resolved["runtime"]); got != "libbase shell" {
		t.Fatalf("runtime holds %s", got)
	}
	if got := describe(resolved["tools"]); got != "app libextra loader postman" {
		t.Fatalf("tools holds %s", got)
	}
	if pin := resolved["tools"][0]; pin.Path != "pool/main/a/app/app_1.0-1_amd64.deb" || pin.Size != 10 || !strings.HasSuffix(pin.SHA256, "1") {
		t.Fatalf("the pin of app is %+v", pin)
	}

	_, err = Resolve(index(t, release), map[string]Tree{
		"runtime": {Packages: []string{"shell"}},
		"middle":  {Over: []string{"runtime"}, Packages: []string{"libbase"}},
		"top":     {Over: []string{"middle"}, Packages: []string{"app"}},
	})
	if err == nil || !strings.Contains(err.Error(), "name every tree beneath it") {
		t.Fatalf("a tree over a tree that is over another must name both, got %v", err)
	}
}
