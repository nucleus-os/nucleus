// Package winproton runs Windows programs on the Linux host under Valve's
// Proton: the runner tree the checkout holds, and the sandbox a program runs
// in, with a private prefix, no network, an X server of its own and, when it
// renders, one GPU. The runner affects execution only, so it stays outside
// the Windows SDK trees and no build reads it.
package winproton

import (
	"context"
	"crypto/sha256"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"

	"github.com/nucleus-os/nucleus/collider/internal/cache"
)

const (
	// Directory is where the checkout holds the runner trees, beside the
	// Windows SDK trees, so either acquisition can run first.
	Directory = ".nucleus/windows-proton"
	// Tree is Valve Proton Experimental, Steam app 1493710, public build
	// 27263902, by TreeDigest.
	Tree = "82584c7e51e281d28599998248e630a9f13dc75fdc0f4d670b84014c7683b64b"
	// Mount is where a sandboxed program sees the runner.
	Mount = "/proton"
	// AppMount is where it sees its own directory.
	AppMount = "/tmp/app"
)

// Store is the checkout's runner store.
func Store(workspace string) cache.Store { return cache.At(filepath.Join(workspace, Directory)) }

// Use leases the runner tree from store, importing it from source, a
// restored Steam depot, when the store lacks it or holds it damaged.
// Without a source it only finds the tree: a tree that fails its digest
// stays where it is, to be examined, rather than being removed with nothing
// to replace it.
func Use(ctx context.Context, store cache.Store, tree, source string) (cache.Lease, error) {
	var found string
	valid := func(dir string) bool {
		digest, err := TreeDigest(dir)
		if err != nil {
			found = err.Error()
		} else {
			found = "SHA-256 " + digest
		}
		return err == nil && digest == tree
	}
	if source == "" {
		lease, ok, err := store.Find(ctx, tree, valid)
		if err != nil || ok {
			return lease, err
		}
		state := "absent"
		if found != "" {
			state = "damaged, with " + found
		}
		return cache.Lease{}, fmt.Errorf("Proton Experimental %s in %s; import it with TestWindowsProton and NUCLEUS_WINDOWS_PROTON_SOURCE", state, Directory)
	}
	return store.Use(ctx, tree, valid, func(stage string) error {
		if !filepath.IsAbs(source) {
			return fmt.Errorf("expected absolute Proton Experimental source path")
		}
		if err := os.Mkdir(stage, 0700); err != nil {
			return err
		}
		// Import a restored depot. Leave Steam locks, Python caches, user
		// settings and the machine-specific fixup timestamp behind.
		cmd := exec.CommandContext(ctx, "cp", "-a", "--parents", "--reflink=auto",
			"LICENSE", "LICENSE.OFL", "PATENTS.AV1", "contrib", "filelock.py",
			"files/bin", "files/lib", "files/share", "proton", "proton_3.7_tracked_files",
			"steampipe_fixups.json", "steampipe_fixups.py", "toolmanifest.vdf",
			"user_settings.sample.py", "version", stage)
		cmd.Dir = source
		if out, err := cmd.CombinedOutput(); err != nil {
			return fmt.Errorf("import Proton: %w: %s", err, out)
		}
		digest, err := TreeDigest(stage)
		if err != nil {
			return err
		}
		if digest != tree {
			return fmt.Errorf("unexpected Proton Experimental tree SHA-256 %s", digest)
		}
		return nil
	})
}

// TreeDigest hashes every relative name, entry kind, executable bit and
// file or symlink payload under root. It never follows a symlink.
func TreeDigest(root string) (string, error) {
	hash := sha256.New()
	err := filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
		if err != nil || path == root {
			return err
		}
		name, err := filepath.Rel(root, path)
		if err != nil {
			return err
		}
		info, err := entry.Info()
		if err != nil {
			return err
		}
		fmt.Fprintf(hash, "%q %o ", name, info.Mode()&(fs.ModeType|0100))
		switch {
		case entry.IsDir():
			fmt.Fprintln(hash)
		case entry.Type()&fs.ModeSymlink != 0:
			target, err := os.Readlink(path)
			if err != nil {
				return err
			}
			fmt.Fprintf(hash, "%q\n", target)
		case info.Mode().IsRegular():
			file, err := os.Open(path)
			if err != nil {
				return err
			}
			defer file.Close()
			content := sha256.New()
			if _, err := io.Copy(content, file); err != nil {
				return err
			}
			fmt.Fprintf(hash, "%x\n", content.Sum(nil))
		default:
			return fmt.Errorf("unexpected file %s", name)
		}
		return nil
	})
	return fmt.Sprintf("%x", hash.Sum(nil)), err
}

// windowsDirectory is the prefix's C:\windows inside the sandbox.
const windowsDirectory = "/tmp/data/pfx/drive_c/windows"

// Sandbox is the bubblewrap command line a program runs under: the host's
// /usr read-only, a private /tmp holding the prefix, the runner at Mount and
// app at AppMount, each behind a writable overlay, and no network. The
// runner's fonts, Arial among them, are the prefix's: runinprefix skips the
// prefix setup that would link them there.
func Sandbox(proton, app string) []string {
	return []string{"--unshare-all", "--die-with-parent", "--new-session",
		"--ro-bind", "/usr", "/usr", "--symlink", "usr/bin", "/bin", "--symlink", "usr/lib", "/lib",
		"--symlink", "usr/lib64", "/lib64", "--ro-bind", "/etc/fonts", "/etc/fonts",
		"--ro-bind", "/etc/passwd", "/etc/passwd", "--proc", "/proc", "--dev", "/dev",
		"--ro-bind", "/sys/devices/system/cpu", "/sys/devices/system/cpu",
		"--tmpfs", "/tmp", "--dir", "/tmp/home", "--dir", "/tmp/steam", "--dir", "/tmp/data",
		"--overlay-src", proton, "--tmp-overlay", Mount,
		"--overlay-src", app, "--tmp-overlay", AppMount, "--chdir", "/tmp",
		"--overlay-src", filepath.Join(proton, "files/share/fonts"), "--tmp-overlay", windowsDirectory + "/Fonts",
		"--dir", "/tmp/.X11-unix"}
}

// Environment is what the runner reads: its prefix and Steam's directories
// inside the sandbox, and Wine's debug channels.
func Environment(winedebug string) []string {
	return []string{"PATH=/usr/bin:/bin", "HOME=/tmp/home", "LANG=C.UTF-8", "WINEDEBUG=" + winedebug,
		"STEAM_COMPAT_CLIENT_INSTALL_PATH=/tmp/steam", "STEAM_COMPAT_DATA_PATH=/tmp/data",
		// Proton's accessibility bridge needs a session bus the sandbox
		// does not have.
		"PROTON_USE_XALIA=0"}
}

var renderNodePattern = regexp.MustCompile(`^/dev/dri/renderD[0-9]+$`)

// RenderNode follows a link to a DRM render node, such as those under
// /dev/dri/by-path: they name a GPU by its PCI slot, while the kernel can
// number the nodes differently at each boot. A path that leads nowhere is
// returned as it is, for the caller to refuse by the name it was given.
func RenderNode(path string) string {
	if node, err := filepath.EvalSymlinks(path); err == nil {
		return node
	}
	return path
}

// GPU shows the sandbox one GPU, by its DRM render node, and confines
// Vulkan to its driver. Proton's Vulkan reaches the host's driver, so the
// node must be an NVIDIA GPU's: its device files follow from the driver's
// own minor number, and its driver is the only one installed for Vulkan.
func GPU(node string) ([]string, error) {
	if !renderNodePattern.MatchString(node) {
		return nil, fmt.Errorf("%q is no DRM render node", node)
	}
	device, err := filepath.EvalSymlinks("/sys/class/drm/" + filepath.Base(node) + "/device")
	if err != nil {
		return nil, err
	}
	info, err := os.ReadFile("/proc/driver/nvidia/gpus/" + filepath.Base(device) + "/information")
	if err != nil {
		return nil, fmt.Errorf("%s is no NVIDIA GPU, the only driver Windows programs render on here: %w", node, err)
	}
	minor := regexp.MustCompile(`Device Minor:\s+(\d+)`).FindSubmatch(info)
	if minor == nil {
		return nil, fmt.Errorf("the NVIDIA driver reports no device minor for %s", node)
	}
	var args []string
	for _, path := range []string{node, fmt.Sprintf("/dev/nvidia%s", minor[1]), "/dev/nvidiactl", "/dev/nvidia-uvm", "/dev/nvidia-modeset"} {
		args = append(args, "--dev-bind", path, path)
	}
	for _, path := range []string{"/sys/class/drm", device, "/proc/driver/nvidia", "/etc/ld.so.cache"} {
		args = append(args, "--ro-bind", path, path)
	}
	return append(args, "--setenv", "VK_DRIVER_FILES", "/usr/share/vulkan/icd.d/nvidia_icd.json"), nil
}

// HeadlessDisplay starts an X server of the sandbox's own and exports its
// DISPLAY, as a shell fragment: what a program draws reaches no display
// anyone watches.
const HeadlessDisplay = `__EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mesa.json Xvfb -displayfd 3 -nolisten tcp 3>/tmp/display &
while ! test -s /tmp/display; do kill -0 "$!"; sleep 0.05; done
export DISPLAY=:$(cat /tmp/display)`

// HostDisplay shows the sandbox the X server display names, whose
// sockets live in /tmp/.X11-unix, with the authority file that admits its
// clients when there is one.
func HostDisplay(display, authority string) []string {
	args := []string{"--ro-bind", "/tmp/.X11-unix", "/tmp/.X11-unix", "--setenv", "DISPLAY", display}
	if authority != "" {
		args = append(args, "--ro-bind", authority, "/tmp/xauthority", "--setenv", "XAUTHORITY", "/tmp/xauthority")
	}
	return args
}

// Setting is a DWORD of the user's registry in the prefix, which a run
// sets before its program starts.
type Setting struct {
	Key, Name string
	Value     uint32
}

// DPI is the prefix's display DPI, which Wine reports as every monitor's:
// 96 is a scale of 1, 144 of 1.5.
func DPI(dpi int) Setting {
	return Setting{Key: `Control Panel\Desktop`, Name: "LogPixels", Value: uint32(dpi)}
}

// Direct3D12 is what the sandbox adds for a program that uses Direct3D 12:
// the runner's VKD3D-Proton and DXVK libraries, which translate Direct3D 12
// and DXGI to Vulkan, and the override that loads them in place of Wine's
// own. runinprefix skips the prefix setup that would install them, so they
// are bound into the prefix's system directory, where Windows keeps its own
// and where Dawn loads them from. Wine keeps them as it makes the prefix.
func Direct3D12(proton string) (bindings, env []string) {
	for _, dll := range []struct{ name, provider string }{
		{"d3d12", "vkd3d-proton"}, {"d3d12core", "vkd3d-proton"}, {"dxgi", "dxvk"},
	} {
		library := filepath.Join(proton, "files/lib/wine", dll.provider, "x86_64-windows", dll.name+".dll")
		bindings = append(bindings, "--ro-bind", library, windowsDirectory+"/system32/"+dll.name+".dll")
	}
	return bindings, []string{"WINEDLLOVERRIDES=d3d12,d3d12core,dxgi=n"}
}

// Run is the shell command that runs program, in AppMount, with the
// arguments that follow it, and exits as it exits. headless starts the X
// server it draws to; otherwise it draws to the display HostDisplay shows.
// Each setting is in the prefix before the program starts.
func Run(program string, headless bool, settings []Setting) []string {
	script := "exec " + Mount + `/proton runinprefix "$@"`
	for _, setting := range slices.Backward(settings) {
		script = fmt.Sprintf(`%s/proton runinprefix reg add 'HKCU\%s' /v %s /t REG_DWORD /d %d /f >/dev/null
%s`, Mount, setting.Key, setting.Name, setting.Value, script)
	}
	if headless {
		script = HeadlessDisplay + "\n" + script
	}
	return []string{"sh", "-ec", script, "program", AppMount + "/" + program}
}
