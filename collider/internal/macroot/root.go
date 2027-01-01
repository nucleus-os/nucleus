// Package macroot describes what a macOS action runs in: the role's Xcode
// where the host holds it, the signed system volume, and a directory of the
// action's own. Collider finds that Xcode and its tools once, outside any
// profile, and an action runs those paths: none asks the host which Xcode
// it selects.
package macroot

import (
	"bytes"
	"encoding/json"
	"encoding/xml"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
)

// Installed is the developer directory of an Xcode in its usual place. A
// compile names the selected Xcode's files under it in what it writes,
// wherever the host keeps that Xcode, so a product carries no host's choice
// and a debugger on a Mac that holds Xcode there finds the SDK.
const Installed = "/Applications/Xcode.app/Contents/Developer"

// Target is what every macOS product is compiled for.
const Target = "arm64-apple-macos27"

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
	// Version is Xcode's version and build as collider/roles.json declares
	// them, "Xcode 27.3 (27C47)".
	Version string
}

// Applications is where a host keeps its Xcodes.
const Applications = "/Applications"

// Selection returns the developer directory the host selects, whatever the
// caller's environment names. SwiftPM's build service reads the same
// setting.
func Selection() (string, error) {
	command := exec.Command("/usr/bin/xcode-select", "--print-path")
	command.Env = []string{"PATH=" + Path}
	var stderr bytes.Buffer
	command.Stderr = &stderr
	output, err := command.Output()
	if err != nil {
		return "", fmt.Errorf("read the developer directory this host selects: %w: %s", err, stderr.String())
	}
	return strings.TrimSpace(string(output)), nil
}

var (
	found   sync.Mutex
	located = map[string]func() (Xcode, error){}
)

// Role returns the Xcode a macOS action runs: the one of the host's whose
// version and build are declared, as collider/roles.json states them. The
// host's selection and the caller's environment choose nothing, so a Mac
// that keeps several Xcodes, or selects another, builds with the role's. A
// host that holds no such Xcode builds with the one it selects, whose
// version then differs from the declaration. It is read once for the
// process.
func Role(declared string) (Xcode, error) {
	found.Lock()
	locate := located[declared]
	if locate == nil {
		locate = sync.OnceValues(func() (Xcode, error) {
			selection, err := Selection()
			if err != nil {
				return Xcode{}, err
			}
			return Locate(declared, selection, Applications)
		})
		located[declared] = locate
	}
	found.Unlock()
	return locate()
}

// Locate returns the Xcode whose version is declared among the one at
// selection and the applications of a directory, in the order of their
// names, and otherwise the one at selection.
func Locate(declared, selection, applications string) (Xcode, error) {
	candidates := []string{selection}
	installed, err := filepath.Glob(filepath.Join(applications, "*.app", "Contents", "Developer"))
	if err != nil {
		return Xcode{}, err
	}
	for _, developer := range append(candidates, installed...) {
		if xcode, err := At(developer); err == nil && xcode.Version == declared {
			return xcode, nil
		}
	}
	xcode, err := At(selection)
	if err != nil {
		return Xcode{}, fmt.Errorf("this host holds no %s under %s, and selects none: %w", declared, applications, err)
	}
	return xcode, nil
}

// At returns the Xcode whose developer directory is developer.
func At(developer string) (Xcode, error) {
	resolved, err := filepath.EvalSymlinks(developer)
	if err != nil {
		return Xcode{}, fmt.Errorf("resolve the developer directory: %w", err)
	}
	if filepath.Base(resolved) != "Developer" || filepath.Base(filepath.Dir(resolved)) != "Contents" {
		return Xcode{}, fmt.Errorf("%s is no Xcode: no application holds it", developer)
	}
	xcode := Xcode{Application: filepath.Dir(filepath.Dir(resolved)), Developer: resolved}
	if xcode.Version, err = version(xcode.Application); err != nil {
		return Xcode{}, err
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
	sdkVersion, err := SDKVersion(xcode.SDK)
	if err != nil {
		return Xcode{}, err
	}
	xcode.SDK = filepath.Join(sdks, "MacOSX"+sdkVersion+".sdk")
	if info, err := os.Stat(xcode.SDK); err != nil || !info.IsDir() {
		return Xcode{}, fmt.Errorf("%s names no SDK for its version %s", sdks, sdkVersion)
	}
	return xcode, nil
}

// SDKVersion identifies the installed SDK independently of the deployment floor.
func SDKVersion(path string) (string, error) {
	var settings struct{ Version string }
	data, err := os.ReadFile(filepath.Join(path, "SDKSettings.json"))
	if err == nil {
		err = json.Unmarshal(data, &settings)
	}
	if err != nil {
		return "", fmt.Errorf("read the version of %s: %w", path, err)
	}
	if settings.Version == "" {
		return "", fmt.Errorf("missing SDK version in %s", path)
	}
	return settings.Version, nil
}

// version reads an Xcode's version and build from the application, in the
// form collider/roles.json declares them. Asking xcodebuild would start a
// program of the Xcode the host selects.
func version(application string) (string, error) {
	path := filepath.Join(application, "Contents", "version.plist")
	data, err := os.ReadFile(path)
	if err != nil {
		return "", fmt.Errorf("read the version of %s: %w", application, err)
	}
	// Every value of the list is a string, so keys and values pair up.
	var list struct {
		Keys   []string `xml:"dict>key"`
		Values []string `xml:"dict>string"`
	}
	if err := xml.Unmarshal(data, &list); err != nil {
		return "", fmt.Errorf("read %s: %w", path, err)
	}
	if len(list.Keys) != len(list.Values) {
		return "", fmt.Errorf("%s holds a value that is no string", path)
	}
	values := map[string]string{}
	for index, key := range list.Keys {
		values[key] = list.Values[index]
	}
	short, build := values["CFBundleShortVersionString"], values["ProductBuildVersion"]
	if short == "" || build == "" {
		return "", fmt.Errorf("%s states no version and build", path)
	}
	return fmt.Sprintf("Xcode %s (%s)", short, build), nil
}

// Key is the Xcode a key names: its usual place, whatever directory a host
// keeps the role's Xcode in. A recipe whose arguments name Xcode's files
// derives its key from this one and runs with the host's.
var Key = Xcode{
	Application: filepath.Dir(filepath.Dir(Installed)),
	Developer:   Installed,
	Platform:    filepath.Join(Installed, "Platforms", "MacOSX.platform"),
	SDK:         filepath.Join(Installed, "Platforms", "MacOSX.platform", "Developer", "SDKs", "MacOSX.sdk"),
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
