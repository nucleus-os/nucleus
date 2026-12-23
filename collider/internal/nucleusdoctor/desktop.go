package nucleusdoctor

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/nucleusbuild"
	"github.com/nucleus-os/nucleus/collider/internal/nucleusrun"
)

// Proton reports compiler, locked SDK and runner problems independently.
func Proton(ctx context.Context, project string) Report {
	report := Report{Ready: true}
	if pin, err := nucleusbuild.Selection(project); err != nil {
		report.add("sdk", "", err.Error())
	} else {
		report.add("sdk", pin.Version, "")
	}
	if layout, err := nucleusbuild.WindowsTools(); err != nil {
		report.add("toolchain", "", err.Error())
	} else {
		report.add("toolchain", layout.SDK, "")
	}
	if root, _, err := nucleusrun.ProtonInputs(); err != nil {
		report.add("proton", "", err.Error())
	} else {
		report.add("proton", root, "")
	}
	return report
}

// Desktop inspects the native Swift toolchain, project lock and display prerequisites.
func Desktop(ctx context.Context, project string) Report {
	report := Report{Ready: true}
	platform := nucleusbuild.NativePlatform()
	if platform == "macos" && runtime.GOARCH != "arm64" || platform != "macos" && runtime.GOARCH != "amd64" {
		report.add("host", "", "use Apple silicon on macOS or x86_64 on Linux and Windows")
	}
	version, err := exec.CommandContext(ctx, "swift", "--version").Output()
	if err != nil || !strings.Contains(string(version), "Swift version 6.4.4 ") {
		report.add("swift", "", "install Swift 6.4.4 and put swift on PATH")
	} else {
		report.add("swift", "6.4.4", "")
	}
	if pin, err := nucleusbuild.Selection(project); err != nil {
		report.add("sdk", "", err.Error())
	} else {
		report.add("sdk", pin.Version, "")
	}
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
			report.add("libraries", "", "install pkgconf and the Linux development packages listed in the Nucleus SDK README")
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
