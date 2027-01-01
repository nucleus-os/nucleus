package fixture

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkfixture"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkrepo"
)

// TestCandidateSwitch uses two offline repositories and two unpublished
// implementations. Observe the linked code, including a candidate-only API.
func TestCandidateSwitch(t *testing.T) {
	if os.Getenv("BITMEADOW_SDK_RELEASE") == "" {
		t.Skip("requires the joined consumer's stock Swift installation")
	}
	t.Setenv("GIT_ALLOW_PROTOCOL", "file")
	root := t.TempDir()
	write := func(dir, name, text string) {
		t.Helper()
		path := filepath.Join(dir, name)
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(text), 0644); err != nil {
			t.Fatal(err)
		}
	}
	library := func(dir, name, source string) {
		write(dir, "Package.swift", fmt.Sprintf(`// swift-tools-version: 6.4
import PackageDescription
let package = Package(name: "%[1]s", products: [.library(name: "%[1]s", targets: ["%[1]s"])], targets: [.target(name: "%[1]s")])
`, name))
		write(dir, "Sources/"+name+"/Value.swift", source)
	}
	repository := func(name, module string) (string, string) {
		dir := filepath.Join(root, name)
		library(dir, module, "public let value = \""+name+"\"")
		if err := archive.Write(dir, dir+".tar"); err != nil {
			t.Fatal(err)
		}
		version, err := sdkrepo.Materialize(t.Context(), dir+".tar", dir+"-repo")
		if err != nil {
			t.Fatal(err)
		}
		path := filepath.Join(dir+"-repo", name+".git")
		if name != "bitmeadow-sdk" {
			if err := os.Rename(filepath.Join(dir+"-repo", "bitmeadow-sdk.git"), path); err != nil {
				t.Fatal(err)
			}
		}
		return path, version
	}
	sdk, _ := repository("bitmeadow-sdk", "Bitmeadow")
	other, version := repository("other", "Other")
	manifest := fmt.Sprintf(`// swift-tools-version: 6.4
import PackageDescription
let package = Package(name: "Probe", dependencies: [
    .package(url: "%s", from: "0.9999.0"),
    .package(url: "%s", exact: "%s")
], targets: [.executableTarget(name: "Probe", dependencies: [
    .product(name: "Bitmeadow", package: "bitmeadow-sdk"),
    .product(name: "Other", package: "other")
])])
`, sdkfixture.URL, other, version)
	app := filepath.Join(root, "app")
	write(app, "Package.swift", manifest)
	write(app, "Sources/Probe/main.swift", "import Bitmeadow\nimport Other\nprint(Bitmeadow.value, Other.value)")
	run := func(dir, op string, args ...string) string {
		t.Helper()
		cmd := isolatedSwift(t, dir+"-state", dir, op, args...)
		output, err := cmd.CombinedOutput()
		if err != nil {
			t.Fatalf("%v: %s", err, output)
		}
		return strings.TrimSpace(string(output))
	}
	run(app, "package", "config", "set-mirror", "--original", sdkfixture.URL, "--mirror", "file://"+sdk)
	check := func(dir, want string) {
		t.Helper()
		if got := run(dir, "run", "Probe"); !strings.HasSuffix(got, want+" other") {
			t.Fatalf("wanted %s other, got %s", want, got)
		}
	}
	check(app, "bitmeadow-sdk")
	lock := func(dir string) []byte {
		data, err := os.ReadFile(filepath.Join(dir, "Package.resolved"))
		if err != nil {
			t.Fatal(err)
		}
		return data
	}
	before := lock(app)
	for _, value := range []string{"first", "second"} {
		dir := filepath.Join(root, value)
		local := filepath.Join(dir, "bitmeadow-sdk")
		library(local, "Bitmeadow", "public let preview = \""+value+"\"")
		write(dir, "Package.swift", manifest)
		write(dir, "Package.resolved", string(before))
		write(dir, "Package@swift-6.4.swift", string(sdkrepo.Override([]byte(manifest), local)))
		write(dir, "Sources/Probe/main.swift", "import Bitmeadow\nimport Other\nprint(Bitmeadow.preview, Other.value)")
		check(dir, value)
		if got := lock(dir); !bytes.Contains(got, []byte(version)) || bytes.Contains(got, []byte("bitmeadow-sdk")) {
			t.Fatal("unexpected candidate pins")
		}
	}
	check(app, "bitmeadow-sdk")
	if !bytes.Equal(before, lock(app)) {
		t.Fatal("changed original pins")
	}
}
