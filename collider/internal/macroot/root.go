// Package macroot describes what a macOS action runs in: the selected Xcode
// where the host holds it, the signed system volume, and a directory of the
// action's own. Collider resolves Xcode's directories and tools once,
// outside any profile, and an action runs those paths: none asks the host
// which Xcode it selects.
package macroot

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"

	"github.com/nucleus-os/nucleus/collider/internal/process"
)

// Installed is the developer directory of an Xcode in its usual place. A
// compile names the selected Xcode's files under it in what it writes,
// wherever the host keeps that Xcode, so a product carries no host's choice
// and a debugger on a Mac that holds Xcode there finds the SDK.
const Installed = "/Applications/Xcode.app/Contents/Developer"

// Path is the system's program directories, which the sealed volume holds.
const Path = "/usr/bin:/bin:/usr/sbin:/sbin"

// Xcode is the selected Xcode's directories, under the developer directory
// as the kernel resolves it.
type Xcode struct {
	// Application is what an action reads of Xcode: the application that
	// holds the developer directory, whose tools load frameworks the
	// application keeps beside it.
	Application string
	// Developer is the developer directory and Platform the macOS platform,
	// which holds Swift Testing.
	Developer, Platform string
	// SDK is the macOS SDK by the name that carries its version.
	SDK string
}

var selected = sync.OnceValues(func() (Xcode, error) {
	developer, named := os.LookupEnv("DEVELOPER_DIR")
	if !named {
		command := exec.Command("/usr/bin/xcode-select", "--print-path")
		var stderr bytes.Buffer
		command.Stderr = &stderr
		output, err := command.Output()
		if err != nil {
			return Xcode{}, fmt.Errorf("read the selected developer directory: %w: %s", err, stderr.String())
		}
		developer = strings.TrimSpace(string(output))
	}
	return At(developer)
})

// Selected returns the Xcode the caller selects: the one DEVELOPER_DIR
// names, and otherwise the host's. It is read once for the process.
func Selected() (Xcode, error) {
	return selected()
}

// At returns the Xcode whose developer directory is developer.
func At(developer string) (Xcode, error) {
	resolved, err := filepath.EvalSymlinks(developer)
	if err != nil {
		return Xcode{}, fmt.Errorf("resolve the developer directory: %w", err)
	}
	xcode := Xcode{Application: resolved, Developer: resolved}
	if application := filepath.Dir(filepath.Dir(resolved)); filepath.Base(resolved) == "Developer" && filepath.Base(filepath.Dir(resolved)) == "Contents" {
		xcode.Application = application
	}
	xcode.Platform = filepath.Join(resolved, "Platforms", "MacOSX.platform")
	sdks := filepath.Join(xcode.Platform, "Developer", "SDKs")
	xcode.SDK = filepath.Join(sdks, "MacOSX.sdk")
	for _, directory := range []string{xcode.SDK, xcode.Toolchain()} {
		if info, err := os.Stat(directory); err != nil || !info.IsDir() {
			return Xcode{}, fmt.Errorf("%s is no Xcode: it holds no %s", developer, strings.TrimPrefix(directory, resolved+string(filepath.Separator)))
		}
	}
	// Xcode's own builds name the SDK through the link that carries its
	// version, and a compile records the name it was given: a debugger
	// finds the SDK of a product by it.
	var settings struct{ Version string }
	data, err := os.ReadFile(filepath.Join(xcode.SDK, "SDKSettings.json"))
	if err == nil {
		err = json.Unmarshal(data, &settings)
	}
	if err != nil {
		return Xcode{}, fmt.Errorf("read the version of %s: %w", xcode.SDK, err)
	}
	xcode.SDK = filepath.Join(sdks, "MacOSX"+settings.Version+".sdk")
	if info, err := os.Stat(xcode.SDK); err != nil || !info.IsDir() {
		return Xcode{}, fmt.Errorf("%s names no SDK for its version %s", sdks, settings.Version)
	}
	return xcode, nil
}

// Toolchain is the directory of Xcode's own toolchain, which holds the
// compilers under bin and what they load under lib and include.
func (xcode Xcode) Toolchain() string {
	return filepath.Join(xcode.Developer, "Toolchains", "XcodeDefault.xctoolchain", "usr")
}

// Tool returns the path of one of Xcode's programs: the toolchain's, or the
// developer directory's own.
func (xcode Xcode) Tool(name string) (string, error) {
	for _, directory := range []string{filepath.Join(xcode.Toolchain(), "bin"), filepath.Join(xcode.Developer, "usr", "bin")} {
		path := filepath.Join(directory, name)
		if info, err := os.Stat(path); err == nil && !info.IsDir() {
			return path, nil
		}
	}
	return "", fmt.Errorf("%s holds no %s", xcode.Developer, name)
}

// Map returns the prefix map that names the developer directory as
// Installed in what a compiler writes.
func (xcode Xcode) Map() string {
	return xcode.Developer + "=" + Installed
}

// Action returns the root and the environment of an action that owns
// directory. The root shows Xcode and the system volume to read and the
// directory to write. The environment is fixed: a home and a temporary
// directory inside the directory, the system's programs, and the developer
// directory and SDK by path. Nothing of the caller's reaches the action.
//
// A build system starts some developer tools by name alone. For each of
// those names the host's /usr/bin holds a launcher that asks the host which
// Xcode it selects, so Xcode's own program directories come first: a name
// finds Xcode's program where Xcode holds it. Git finds its configuration
// and its helpers beside the path it was started by, and a link elsewhere
// sends it to the Xcode its build names instead.
func (xcode Xcode) Action(directory string) (*process.Root, []string, error) {
	home, temporary := filepath.Join(directory, "home"), filepath.Join(directory, "tmp")
	for _, path := range []string{home, temporary} {
		if err := os.MkdirAll(path, 0755); err != nil {
			return nil, nil, err
		}
	}
	search := filepath.Join(xcode.Toolchain(), "bin") + ":" + filepath.Join(xcode.Developer, "usr", "bin") + ":" + Path
	root := (&process.Root{}).Read(xcode.Application).Write(directory)
	return root, []string{
		// Foundation reads its home from CFFIXED_USER_HOME, and everything
		// else from HOME.
		"HOME=" + home,
		"CFFIXED_USER_HOME=" + home,
		"TMPDIR=" + temporary,
		"PATH=" + search,
		"DEVELOPER_DIR=" + xcode.Developer,
		"SDKROOT=" + xcode.SDK,
		"TZ=UTC",
		// Git looks for a repository no higher than the action's directory,
		// which lies inside the checkout.
		"GIT_CEILING_DIRECTORIES=" + directory,
	}, nil
}
