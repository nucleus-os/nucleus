package webtrial

import (
	"crypto/sha256"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/webport"
	"github.com/nucleus-os/nucleus/collider/internal/webrender"
	"github.com/nucleus-os/nucleus/collider/internal/website"
	"github.com/nucleus-os/nucleus/collider/internal/webskia"
)

// Diagnostic stages remain individually selectable. Only these ordered suites
// can issue or validate the manifest for a clean qualification run.
const buildStages = `web-products webgpu-build native draw
 swift runtime rasterizer renderer
 linux-notebook linux-deps linux-text linux-land`
const checks = `linux-notebook-check linux-check offscreen direct graphite split single upstream control canvas hybrid
 canvasCompactTextMotion hybridCompactTextMotion
 canvasBoundAnalyticTextMotion hybridBoundAnalyticTextMotion
 probe-orbit probe-pelagia probe-record-notes probe-static-notes probe-notes probe-reference probe-land land-compare`

func sitePath(d, name string) string { return filepath.Join(d, "products", website.Name(name)) }

// Export all inputs first so a failed task never replaces a working preview.
func webProducts(t *testing.T, root, d string) {
	must := check(t)
	names := []string{webskia.Name, webrender.Name, webport.Name, "web.app.browser"}
	for _, app := range website.Names {
		names = append(names, website.Name(app))
	}
	temp, err := os.MkdirTemp(d, "stage-")
	must(err)
	defer os.RemoveAll(temp)
	args := append([]string{"build"}, names...)
	for _, name := range names {
		args = append(args, "--output", name+":tree="+temp+"/"+name+".tar")
	}
	cmd := exec.CommandContext(t.Context(), "collider", args...)
	cmd.Dir, cmd.Stdout, cmd.Stderr = root, os.Stdout, os.Stderr
	must(cmd.Run())
	must(os.Mkdir(temp+"/products", 0755))
	for _, name := range names {
		must(archive.Extract(temp+"/"+name+".tar", temp+"/products/"+name))
	}
	must(os.RemoveAll(d + "/products"))
	must(os.Rename(temp+"/products", d+"/products"))
}

func sourceTree(t *testing.T, root string) string {
	t.Helper()
	git := func(args ...string) string {
		cmd := exec.CommandContext(t.Context(), "git", args...)
		cmd.Dir = root
		data, err := cmd.Output()
		check(t)(err)
		return strings.TrimSpace(string(data))
	}
	if status := git("status", "--porcelain", "--untracked-files=all"); status != "" {
		t.Fatalf("qualification needs a clean checkout: %s", status)
	}
	return git("rev-parse", "HEAD^{tree}")
}

// Include all artifacts consumed by the browser and Linux probes. A direct
// diagnostic relink or truncated artifact must invalidate qualification.
func manifest(t *testing.T, d, tree string) string {
	t.Helper()
	var result strings.Builder
	fmt.Fprintln(&result, tree)
	files := strings.Fields("linux/landscape swift.wasm one.rgba two.rgba hd.rgba uhd.rgba hd-motion.rgba uhd-motion.rgba products/web.skia/resources/fonts/Roboto-Regular.ttf chrome-headless-shell-linux64/chrome-headless-shell")
	files = append(files, "linux/notebook", "offscreen", "wgpu/lib/libwgpu_native.so", "stream.rgba")
	for _, name := range website.Names {
		check(t)(filepath.WalkDir(sitePath(d, name), func(path string, entry os.DirEntry, err error) error {
			if err != nil || entry.IsDir() {
				return err
			}
			if !entry.Type().IsRegular() {
				return fmt.Errorf("unexpected site entry %s", path)
			}
			rel, err := filepath.Rel(d, path)
			files = append(files, rel)
			return err
		}))
	}
	for _, name := range strings.Fields("draw single products/web.app.browser/browser") {
		files = append(files, name+".mjs", name+".wasm")
	}
	for _, name := range files {
		f, err := os.Open(filepath.Join(d, name))
		check(t)(err)
		h := sha256.New()
		n, err := io.Copy(h, f)
		check(t)(f.Close())
		check(t)(err)
		if n == 0 {
			t.Fatalf("empty %s", name)
		}
		fmt.Fprintf(&result, "%x  %s\n", h.Sum(nil), name)
	}
	return result.String()
}

func suite(t *testing.T, root, d, src, mode string) {
	must := check(t)
	tree := sourceTree(t, root)
	record := d + "/build.sha256"
	stages := checks
	switch mode {
	case "build":
		stages = buildStages
		if err := os.Remove(record); err != nil && !os.IsNotExist(err) {
			t.Fatal(err)
		}
	case "qualify-wayland":
		stages = "probe-wayland-orbit probe-wayland-land"
	}
	verify := func() {
		data, err := os.ReadFile(record)
		must(err)
		if string(data) != manifest(t, d, tree) {
			t.Fatal("checkout or trial outputs changed since build")
		}
	}
	if mode != "build" {
		verify()
	}
	for _, stage := range strings.Fields(stages) {
		t.Log("Running", stage)
		if mode != "build" && stage != "linux-check" && stage != "linux-notebook-check" && stage != "land-compare" && stage != "offscreen" {
			guardedProbe(t, func() { runStage(t, root, d, src, stage) })
		} else {
			runStage(t, root, d, src, stage)
		}
	}
	if sourceTree(t, root) != tree {
		t.Fatal("source tree changed during " + mode)
	}
	if mode == "build" {
		must(os.WriteFile(record, []byte(manifest(t, d, tree)), 0644))
	} else {
		verify()
	}
}

// Grouped Linux/NVIDIA checks stop at the first new GPU fault. Keep individual
// recovery probes available for explicit diagnosis.
func guardedProbe(t *testing.T, run func()) {
	journal := func() string {
		data, err := exec.CommandContext(t.Context(), "journalctl", "-k", "-b", "--no-pager", "-o", "short-monotonic").Output()
		check(t)(err)
		var faults []string
		for _, line := range strings.Split(string(data), "\n") {
			if strings.Contains(line, "NVRM: Xid") {
				faults = append(faults, line)
			}
		}
		return strings.Join(faults, "\n")
	}
	before := journal()
	defer func() {
		time.Sleep(time.Second)
		if after := journal(); after != before {
			t.Errorf("kernel GPU fault log changed: %s", after)
			t.FailNow()
		}
	}()
	run()
}
