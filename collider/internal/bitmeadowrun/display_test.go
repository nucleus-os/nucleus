package bitmeadowrun

import (
	"context"
	"flag"
	"image/png"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowbuild"
)

var displayPackage = flag.String("display-package", "", "open a static test window with this SDK package tar")

// TestDisplayLaunch is opt-in because it opens a real window on the host.
// Use the candidate slice before any public version includes the host.
func TestDisplayLaunch(t *testing.T) {
	if *displayPackage == "" {
		t.Skip("requires a display and an SDK package")
	}
	project := t.TempDir()
	if err := archive.Extract(*displayPackage, filepath.Join(project, "bitmeadow-sdk")); err != nil {
		t.Fatal(err)
	}
	const manifest = `// swift-tools-version: 6.4
import PackageDescription
let package = Package(
    name: "StaticWindow", platforms: [.macOS("27")],
    dependencies: [.package(path: "bitmeadow-sdk")],
    targets: [.executableTarget(name: "StaticWindow", dependencies: [
        .product(name: "Bitmeadow", package: "bitmeadow-sdk")
    ])])
`
	if err := os.WriteFile(filepath.Join(project, "Package.swift"), []byte(manifest), 0600); err != nil {
		t.Fatal(err)
	}
	const window = `import Bitmeadow

@main
struct StaticWindow: App {
    var body: some Scene {
        WindowGroup("Static window") { Label("Hello") }
    }
}
`
	sources := filepath.Join(project, "Sources", "StaticWindow")
	if err := os.MkdirAll(sources, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(sources, "Window.swift"), []byte(window), 0600); err != nil {
		t.Fatal(err)
	}
	build := func(args ...string) string {
		cmd := exec.CommandContext(t.Context(), "swift", append([]string{"build"}, args...)...)
		cmd.Dir = project
		cmd.Stderr = os.Stderr
		out, err := cmd.Output()
		if err != nil {
			t.Fatalf("build: %v: %s", err, out)
		}
		return strings.TrimSpace(string(out))
	}
	build()
	app := bitmeadowbuild.Desktop{Platform: bitmeadowbuild.NativePlatform(), Product: "StaticWindow",
		Executable: filepath.Join(build("--show-bin-path"), "StaticWindow")}
	exe, cleanup, err := prepareDesktop(t.Context(), app)
	if err != nil {
		t.Fatal(err)
	}
	defer cleanup()
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, exe)
	cmd.Dir = project
	cmd.Stderr = os.Stderr
	path := filepath.Join(project, "first.png")
	if err := checkDesktop(ctx, cmd, path, ""); err != nil {
		t.Fatal(err)
	}
	f, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	frame, err := png.Decode(f)
	if err != nil {
		t.Fatal(err)
	}
	bounds := frame.Bounds()
	first := frame.At(0, 0)
	for y := 0; y < bounds.Dy(); y++ {
		for x := 0; x < bounds.Dx(); x++ {
			if frame.At(x, y) != first {
				t.Logf("presented and captured a %dx%d window", bounds.Dx(), bounds.Dy())
				return
			}
		}
	}
	t.Fatal("the static label produced a uniform frame")
}
