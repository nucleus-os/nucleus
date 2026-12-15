package webtrial

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"
)

func chrome(t *testing.T, root, d, src, stage, node string) {
	ctx := t.Context()
	must := check(t)
	render := os.Getenv("NUCLEUS_TEST_DRM_RENDER_NODE")
	if !regexp.MustCompile("^/dev/dri/renderD[0-9]+$").MatchString(render) {
		t.Fatal("select the qualified render node")
	}
	pci, e := filepath.EvalSymlinks("/sys/class/drm/" + filepath.Base(render) + "/device")
	must(e)
	cards, e := filepath.Glob(pci + "/drm/card[0-9]*")
	must(e)
	if len(cards) != 1 {
		t.Fatal("ambiguous card")
	}
	info, e := os.ReadFile("/proc/driver/nvidia/gpus/" + filepath.Base(pci) + "/information")
	must(e)
	model := regexp.MustCompile("(?m)^Model:\\s+(.+)$").FindSubmatch(info)
	minor := regexp.MustCompile("(?m)^Device Minor:\\s+([0-9]+)$").FindSubmatch(info)
	if len(model) != 2 || len(minor) != 2 {
		t.Fatal("missing NVIDIA identity")
	}
	expected, e := json.Marshal(string(model[1]))
	must(e)
	loader, e := os.ReadFile(root + "/platforms/web/qualification/consumer.js")
	must(e)
	runtime, _, ok := strings.Cut(string(loader), "async function run()")
	if !ok {
		t.Fatal("consumer runtime changed")
	}
	page := "<!doctype html><body><script>const mode='" + stage + "',expectedGPU=" + string(expected) + ";\n" + runtime + "</script><script type=module src='trial/run.js'></script>"
	must(os.WriteFile(d+"/index.html", []byte(page), 0600))
	limit := time.Minute
	if stage == "probe-endurance-pelagia" {
		limit = 15 * time.Minute
	}
	timeout, cancel := context.WithTimeout(ctx, limit)
	defer cancel()
	// Chromium cannot nest its sandbox here. Expose only this GPU, the
	// pinned browser and read-only inputs inside a fresh offline namespace.
	args := []string{"--unshare-all", "--die-with-parent", "--new-session",
		"--ro-bind", "/usr", "/usr", "--symlink", "usr/lib", "/lib", "--symlink", "usr/lib64", "/lib64",
		"--ro-bind", "/etc/fonts", "/etc/fonts", "--ro-bind", "/etc/ld.so.cache", "/etc/ld.so.cache",
		"--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp", "--ro-bind", "/sys", "/sys",
		"--chdir", "/tmp"}
	if !strings.HasSuffix(stage, "-sdk") {
		args = append(args, "--ro-bind", d+"/chrome-headless-shell-linux64", "/browser")
	}
	for _, dev := range []string{render, "/dev/dri/" + filepath.Base(cards[0]), "/dev/nvidia" + string(minor[1]), "/dev/nvidiactl", "/dev/nvidia-uvm", "/dev/nvidia-modeset"} {
		args = append(args, "--dev-bind", dev, dev)
	}
	if stage == "offscreen" {
		args = append(args, "--ro-bind", src+"/blend.wgsl", "/trial/blend.wgsl")
		args = append(args, "--ro-bind", d+"/offscreen", "/offscreen", "--ro-bind", d+"/wgpu/lib", "/wgpu", "--", "/offscreen", string(model[1]))
		cmd := exec.CommandContext(timeout, "bwrap", args...)
		cmd.Env = []string{"HOME=/tmp", "LD_LIBRARY_PATH=/wgpu", "VK_DRIVER_FILES=/usr/share/vulkan/icd.d/nvidia_icd.json"}
		cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
		must(cmd.Run())
		return
	}
	if strings.HasPrefix(stage, "view") || strings.HasPrefix(stage, "probe-") {
		capture := d + "/capture"
		if strings.HasPrefix(stage, "probe-") {
			capture = d + "/" + stage
		}
		must(os.MkdirAll(capture, 0755))
		app := "/showcase"
		if strings.HasSuffix(stage, "-land") {
			app = "/land"
		}
		if strings.HasSuffix(stage, "-orbit") || strings.HasSuffix(stage, "-pelagia") || strings.HasSuffix(stage, "-notes") {
			app = "/" + stage[strings.LastIndexByte(stage, '-')+1:]
		}
		matrix := stage == "probe-gecko-sdk" || stage == "probe-webkit-sdk"
		checker := src + "/check.mjs"
		if matrix {
			checker = root + "/platforms/web/qualification/matrix.mjs"
		}
		args = append(args, "--ro-bind", node, "/node", "--bind", capture, "/capture",
			"--ro-bind", checker, "/trial/check.mjs")
		if strings.HasSuffix(stage, "-sdk") {
			site := os.Getenv("NUCLEUS_WEB_SITE")
			if !filepath.IsAbs(site) {
				t.Fatal("select an absolute NUCLEUS_WEB_SITE directory")
			}
			args = append(args, "--ro-bind", site, "/public/apps/sdk",
				"--ro-bind", root+"/platforms/web/qualification/delivery.mjs", "/trial/delivery.mjs")
			if next := os.Getenv("NUCLEUS_WEB_UPDATE"); next != "" {
				if !filepath.IsAbs(next) {
					t.Fatal("select an absolute NUCLEUS_WEB_UPDATE directory")
				}
				args = append(args, "--ro-bind", next, "/public/apps/update")
			}
		} else if stage == "probe-find" {
			args = append(args, "--ro-bind", d+"/find-bar", "/find-bar", "--ro-bind", src+"/find.html", "/trial/find.html")
		} else {
			args = append(args, "--ro-bind", sitePath(d, strings.TrimPrefix(app, "/")), "/public/apps"+app)
		}
		if strings.HasPrefix(stage, "probe-ime-") {
			args = append(args, "--ro-bind", d+"/find-bar", "/find-bar", "--setenv", "GTK_IM_MODULE", "ibus")
		}
		if stage == "probe-gecko-sdk" {
			firefox := os.Getenv("NUCLEUS_WEB_FIREFOX")
			if !filepath.IsAbs(firefox) {
				t.Fatal("select an absolute NUCLEUS_WEB_FIREFOX directory")
			}
			args = append(args, "--ro-bind", firefox, "/firefox")
		} else if !matrix && stage != "view-vulkan" {
			args = append(args, "--ro-bind", "/opt/google/chrome", "/chrome")
		}
		// Orca or IBus and Chrome share a disposable session.
		// No host bus, sound devices or user preferences enter this namespace.
		privateBus := matrix || strings.HasPrefix(stage, "probe-orca-") || strings.HasPrefix(stage, "probe-ime-")
		if privateBus {
			args = append(args, "--ro-bind-data", "0", "/etc/passwd",
				"--tmpfs", "/sys/kernel/security", "--dir", "/var/lib/dbus",
				"--perms", "0700", "--dir", "/run/trial",
				"--setenv", "XDG_RUNTIME_DIR", "/run/trial")
		}
		if strings.HasPrefix(stage, "probe-wayland-") {
			display := os.Getenv("WAYLAND_DISPLAY")
			if !regexp.MustCompile("^wayland-[0-9]+$").MatchString(display) {
				t.Fatal("expected a local Wayland display")
			}
			socket := filepath.Join(os.Getenv("XDG_RUNTIME_DIR"), display)
			info, err := os.Stat(socket)
			must(err)
			if info.Mode()&os.ModeSocket == 0 {
				t.Fatal("expected a Wayland socket")
			}
			args = append(args, "--perms", "0700", "--dir", "/run/user/trial",
				"--ro-bind", socket, "/run/user/trial/wayland-0",
				"--setenv", "XDG_RUNTIME_DIR", "/run/user/trial",
				"--setenv", "WAYLAND_DISPLAY", "wayland-0",
				"--setenv", "XDG_SESSION_TYPE", "wayland", "--")
		} else if strings.HasPrefix(stage, "probe-") && stage != "probe-headless" {
			args = append(args, "--symlink", "usr/bin", "/bin", "--dir", "/var/lib/xkb",
				"--ro-bind", "/etc/alternatives/awk", "/etc/alternatives/awk",
				"--", "/usr/bin/xvfb-run", "-e", "/dev/stderr", "-s", "-screen 0 1600x1200x24")
		} else {
			args = append(args, "--")
		}
		if privateBus {
			args = append(args, "dbus-run-session", "--")
		}
		args = append(args, "/node", "/trial/check.mjs", stage, string(model[1]))
		cmd := exec.CommandContext(timeout, "bwrap", args...)
		if privateBus {
			// The private bus resolves its UID. Give it only the test account.
			cmd.Stdin = strings.NewReader(fmt.Sprintf("trial:x:%d:%d::/tmp:/bin/false\n", os.Getuid(), os.Getgid()))
		}
		cmd.Env = []string{"HOME=/tmp", "PATH=/usr/bin:/bin", "LANG=C.UTF-8", "VK_DRIVER_FILES=/usr/share/vulkan/icd.d/nvidia_icd.json"}
		cmd.Stdout = os.Stdout
		cmd.Stderr = os.Stderr
		must(cmd.Run())
		if stage == "probe-ime-sdk" || stage == "probe-orca-sdk" {
			checkCapture(t, capture+"/studio.png", stage, 1340, 820)
			checkCapture(t, capture+"/mobile.png", stage, 390, 820)
			checkNotes(t, capture)
		}
		if strings.HasSuffix(stage, "-sdk") || stage == "probe-find" || stage == "probe-wayland-adapter" || stage == "probe-record-notes" {
			return
		}
		checkCapture(t, capture+"/studio.png", strings.Replace(stage, "wayland-", "", 1), 1340, 820)
		if strings.HasSuffix(stage, "-pace-pelagia") || stage == "probe-endurance-pelagia" {
			return
		}
		if app == "/notes" && stage != "probe-static-notes" {
			checkCapture(t, capture+"/mobile.png", stage, 390, 820)
			checkNotes(t, capture)
		}
		if strings.HasSuffix(stage, "-motion") || app == "/orbit" || app == "/land" || app == "/pelagia" {
			checkCapture(t, capture+"/mobile.png", stage, 390, 1110)
		}
		if app == "/orbit" {
			checkOrbit(t, capture)
		}
		if app == "/pelagia" {
			checkPelagia(t, capture)
		}
		return
	}
	args = append(args, "--ro-bind", src, "/trial")
	for _, file := range []string{"index.html", "swift.wasm", "draw.mjs", "draw.wasm", "single.mjs",
		"single.wasm", "one.rgba", "two.rgba", "hd.rgba", "uhd.rgba",
		"hd-motion.rgba", "uhd-motion.rgba", "stream.rgba"} {
		args = append(args, "--ro-bind-try", d+"/"+file, "/"+file)
	}
	for _, ext := range []string{".mjs", ".wasm"} {
		args = append(args, "--ro-bind-try", d+"/products/web.app.browser/browser"+ext, "/browser"+ext)
	}
	args = append(args, "--", "/browser/chrome-headless-shell", "--no-sandbox", "--enable-logging=stderr",
		"--user-data-dir=/tmp/profile", "--allow-file-access-from-files", "--enable-unsafe-webgpu",
		"--enable-webgpu-developer-features", "--enable-features=Vulkan", "--use-angle=vulkan",
		"--ignore-gpu-blocklist", "--use-vulkan=native", "--disable-vulkan-surface",
		"--enable-dawn-features=allow_unsafe_apis", "file:///index.html")
	cmd := exec.CommandContext(timeout, "bwrap", args...)
	cmd.Env = []string{"HOME=/tmp", "PATH=/usr/bin:/bin", "LANG=C.UTF-8", "VK_DRIVER_FILES=/usr/share/vulkan/icd.d/nvidia_icd.json"}
	cmd.Env = append(cmd.Env, "VK_LOADER_DEBUG=error,warn")
	pipe, e := cmd.StderrPipe()
	must(e)
	must(cmd.Start())
	scan := bufio.NewScanner(pipe)
	passed := false
	for scan.Scan() {
		line := scan.Text()
		t.Log(line)
		if strings.Contains(line, "TRIAL PASS") || strings.Contains(line, "TRIAL FAIL") {
			passed = strings.Contains(line, "TRIAL PASS")
			break
		}
	}
	cancel()
	_ = cmd.Wait()
	if !passed {
		t.Fatal("browser trial failed")
	}

}
