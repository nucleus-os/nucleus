package bitmeadowdoctor

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowbuild"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowrun"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/winprovision"
)

func (report *Report) desktopProject(ctx context.Context, project string) {
	version, err := exec.CommandContext(ctx, "swift", "--version").Output()
	if err != nil || !strings.Contains(string(version), "Swift version 6.4.4 ") {
		report.add("swift", "", "install Swift 6.4.4 and put swift on PATH")
	} else {
		report.add("swift", "6.4.4", "")
	}
	if pin, err := bitmeadowbuild.Effective(ctx, project); err != nil {
		report.add("sdk", "", err.Error())
	} else {
		report.add("sdk", pin.Version, "")
	}
}

// Proton reports compiler, locked SDK and runner problems independently.
// Installation requires a usable project and never implies license acceptance.
func Proton(ctx context.Context, project string, install bool) Report {
	report := Report{Ready: true}
	report.desktopProject(ctx, project)
	if layout, err := bitmeadowbuild.WindowsTools(ctx, install && report.Ready); err != nil {
		report.add("toolchain", "", err.Error())
	} else {
		report.add("toolchain", layout.SDK, "")
	}
	if root, err := winprovision.Runner(ctx, install && report.Ready); err != nil {
		report.add("proton", "", err.Error())
	} else {
		report.add("proton", root, "")
	}
	if err := bitmeadowrun.ProtonSandbox(); err != nil {
		report.add("sandbox", "", err.Error())
	} else {
		report.add("sandbox", "bubblewrap, Xvfb", "")
	}
	if node, _, err := bitmeadowrun.ProtonGPU(); err != nil {
		report.add("gpu", "", err.Error())
	} else {
		report.add("gpu", node, "")
	}
	return report
}

// Desktop inspects the native Swift toolchain, project lock and display prerequisites.
func Desktop(ctx context.Context, project string) Report {
	report := Report{Ready: true}
	platform := bitmeadowbuild.NativePlatform()
	if platform == "macos" && runtime.GOARCH != "arm64" || platform != "macos" && runtime.GOARCH != "amd64" {
		report.add("host", "", "use Apple silicon on macOS or x86_64 on Linux and Windows")
	}
	report.desktopProject(ctx, project)
	switch platform {
	case "linux":
		display := os.Getenv("WAYLAND_DISPLAY")
		if display == "" {
			display = "wayland-0"
		}
		if !filepath.IsAbs(display) {
			display = filepath.Join(os.Getenv("XDG_RUNTIME_DIR"), display)
		}
		if info, err := os.Stat(display); err != nil || info.Mode()&os.ModeSocket == 0 {
			report.add("display", display, "run inside a Wayland session with a reachable compositor socket")
		} else {
			report.add("display", display, "")
		}
		if err := exec.CommandContext(ctx, "pkg-config", "--exists", "libdrm", "gbm", "wayland-client", "vulkan", "xkbcommon", "fontconfig", "freetype2", "libsystemd", "zlib").Run(); err != nil {
			report.add("libraries", "", "install pkgconf and the Linux development packages listed in the Bitmeadow SDK README")
		}
	case "macos":
		if !file("/usr/bin/codesign") {
			report.add("codesign", "", "install the Xcode command line tools")
		}
	case "windows":
		if info, err := os.Stat(os.Getenv("SDKROOT")); err != nil || !info.IsDir() {
			report.add("SDKROOT", "", "reopen the terminal after installing Swift for Windows")
		}
	}
	return report
}
