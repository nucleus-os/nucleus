package bitmeadowbuild

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/androidapp"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/androidlink"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/swiftpmstage"
)

// Result identifies the exact signed APK returned by a successful build.
type Result struct {
	APK           string `json:"apk"`
	ApplicationID string `json:"applicationId"`
	SDK           string `json:"sdk"`
	Revision      string `json:"revision"`
	SHA256        string `json:"sha256"`
}

type config struct{ Target, Entry, ApplicationID string }

var identifier = regexp.MustCompile(`^[A-Za-z_][A-Za-z_0-9]*$`)
var applicationID = regexp.MustCompile(`^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z][a-zA-Z0-9_]*)+$`)

func run(ctx context.Context, dir, tool string, args ...string) ([]byte, error) {
	cmd := exec.CommandContext(ctx, tool, args...)
	cmd.Dir = dir
	cmd.Stderr = os.Stderr
	output, err := cmd.Output()
	if err != nil {
		return nil, fmt.Errorf("%s %s: %w\n%s", tool, args[0], err, output)
	}
	return output, nil
}

func validateTarget(data []byte, target, selected string) error {
	var pkg struct {
		Dependencies []struct {
			SourceControl []struct {
				Identity    string
				Location    struct{ Remote []struct{ URLString string } }
				Requirement requirement
			}
		}
		Targets []struct {
			Name, Type, Path                 string
			Sources                          *[]string
			Resources, Exclude, PluginUsages []json.RawMessage
			Settings                         []struct {
				Kind map[string]struct {
					Value string `json:"_0"`
				}
				Condition json.RawMessage
			}
			Dependencies []struct{ Product []json.RawMessage }
		}
	}
	if err := json.Unmarshal(data, &pkg); err != nil {
		return err
	}
	matches := 0
	for _, dep := range pkg.Dependencies {
		for _, item := range dep.SourceControl {
			if item.Identity != "bitmeadow-sdk" {
				continue
			}
			remote := item.Location.Remote
			if len(remote) != 1 || strings.TrimSuffix(remote[0].URLString, ".git") != source || !item.Requirement.allows(selected) {
				return fmt.Errorf("Package.swift does not accept bitmeadow-sdk %s from %s, resolve the package again", selected, source)
			}
			matches++
		}
	}
	if matches != 1 {
		return fmt.Errorf("Package.swift must declare one bitmeadow-sdk source dependency")
	}
	for _, t := range pkg.Targets {
		if t.Name != target {
			continue
		}
		if t.Type != "executable" || t.Path != "" || t.Sources != nil || len(t.Resources)+len(t.Exclude)+len(t.PluginUsages) > 0 {
			return fmt.Errorf("%s must be an executable with conventional Sources layout and no SwiftPM resources or plugins", target)
		}
		if len(t.Dependencies) != 1 || len(t.Dependencies[0].Product) < 2 || string(t.Dependencies[0].Product[0]) != `"Bitmeadow"` || string(t.Dependencies[0].Product[1]) != `"bitmeadow-sdk"` {
			return fmt.Errorf("%s must depend only on the Bitmeadow product from bitmeadow-sdk", target)
		}
		for _, s := range t.Settings {
			for k, setting := range s.Kind {
				if len(s.Condition) > 0 && string(s.Condition) != "null" || !(k == "interoperabilityMode" && setting.Value == "Cxx" || k == "swiftLanguageMode" && setting.Value == "6") {
					return fmt.Errorf("unsupported SwiftPM setting %s on %s", k, target)
				}
			}
		}
		return nil
	}
	return fmt.Errorf("no SwiftPM target %q", target)
}

func stageApp(ctx context.Context, project, work string, c config, selected string) error {
	data, err := run(ctx, project, "swift", "package", "--scratch-path", filepath.Join(work, "manifest"), "dump-package")
	if err != nil {
		return err
	}
	if err := validateTarget(data, c.Target, selected); err != nil {
		return err
	}
	src := filepath.Join(work, "Sources", c.Target)
	if err := swiftpmstage.CopyTree(filepath.Join(project, "Sources", c.Target), src); err != nil {
		return err
	}
	entry := filepath.Join(src, "BitmeadowEntry.swift")
	f, err := os.OpenFile(entry, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0644)
	if err != nil {
		return err
	}
	if _, err := f.Write(androidapp.Entry(c.Entry)); err != nil {
		f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	manifest := fmt.Sprintf(`// swift-tools-version: 6.4
import PackageDescription
let package = Package(
 name: "%[1]s",
 products: [.library(name: "%[1]s", type: .static, targets: ["%[1]s"])],
 targets: [.target(name: "%[1]s", swiftSettings: [.interoperabilityMode(.Cxx)])],
 cxxLanguageStandard: .cxx20
)
`, c.Target)
	return os.WriteFile(filepath.Join(work, "Package.swift"), []byte(manifest), 0644)
}

func compile(ctx context.Context, work string, c config, sdk SDK, sdks, ndk string) error {
	r := sdk.Requirements
	root := filepath.Join(sdks, r.Swift+"_android.artifactbundle", "swift-android")
	version, err := run(ctx, work, "swiftc", "--version")
	if err != nil {
		return err
	}
	if !bytes.Contains(version, []byte("Swift version 6.4.4 ")) {
		return fmt.Errorf("Swift compiler mismatch: expected %s, got %s", r.Swift, version)
	}
	props, err := os.ReadFile(filepath.Join(ndk, "source.properties"))
	if err != nil {
		return err
	}
	if !regexp.MustCompile(`(?m)^Pkg\.Revision\s*=\s*` + regexp.QuoteMeta(r.NDK) + `\s*$`).Match(props) {
		return fmt.Errorf("NDK mismatch: expected %s", r.NDK)
	}
	host := filepath.Join(work, androidapp.HostSO)
	linkMap := filepath.Join(work, "app.map")
	link, err := androidlink.SharedLink(root, ndk, ndk, r.Target, host, linkMap)
	if err != nil {
		return err
	}
	if _, err := run(ctx, work, "swift", androidapp.CompileArgs(work, sdks, r.Target, sdk.Native, c.Target, "release")...); err != nil {
		return err
	}
	archive := androidapp.AppArchive(work, "Release", c.Target)
	link = append(link, androidapp.LinkInputs(archive, sdk.Native)...)
	if _, err := run(ctx, work, "swiftc", link...); err != nil {
		return err
	}
	if err := androidlink.CheckLinkMap(linkMap); err != nil {
		return err
	}
	notices := map[string]string{}
	for _, name := range []string{"Bitmeadow", "SwiftJava", "SwiftJavaJNICore"} {
		notices[name] = filepath.Join(sdk.Native, "notices", name+".txt")
	}
	return androidapp.StageRuntime(filepath.Join(work, "runtime"), host, sdk.Native, filepath.Join(root, "swift-resources", "usr"), ndk, notices)
}

func assemble(ctx context.Context, project, work string, sdk SDK, ndk string) (string, error) {
	gradle := filepath.Join(work, "gradle")
	if err := swiftpmstage.CopyTree(filepath.Join(sdk.Native, "gradle"), gradle); err != nil {
		return "", err
	}
	if err := swiftpmstage.CopyFile(sdk.AAR, filepath.Join(gradle, "bitmeadow.aar"), 0644); err != nil {
		return "", err
	}
	if err := swiftpmstage.CopyFile(filepath.Join(project, "Android/application.json"), filepath.Join(gradle, "app/application.json"), 0644); err != nil {
		return "", err
	}
	main := filepath.Join(gradle, "app/src/main")
	if err := swiftpmstage.CopyTree(filepath.Join(sdk.Native, "default"), main); err != nil {
		return "", err
	}
	for _, name := range []string{"assets", "res"} {
		from := filepath.Join(project, "Android", name)
		if _, err := os.Stat(from); os.IsNotExist(err) {
			continue
		}
		if err := swiftpmstage.CopyTree(from, filepath.Join(main, name)); err != nil {
			return "", err
		}
	}
	out := filepath.Join(work, "outputs")
	args := []string{":app:assembleDebug", "--no-daemon", "--offline", "-Pbitmeadow.buildRoot=" + out, "-Pbitmeadow.androidNdk=" + ndk, "-Pbitmeadow.nativeLibraries=" + filepath.Join(work, "runtime/lib"), "-Pbitmeadow.runtimeAssets=" + filepath.Join(work, "runtime/assets")}
	if init := os.Getenv("BITMEADOW_GRADLE_INIT"); init != "" {
		args = append(args, "--init-script", init)
	}
	if _, err := run(ctx, gradle, "gradle", args...); err != nil {
		return "", err
	}
	apk := filepath.Join(out, "app/outputs/apk/debug/app-debug.apk")
	signer := filepath.Join(os.Getenv("ANDROID_HOME"), "build-tools", sdk.Requirements.BuildTools, "apksigner")
	if _, err := run(ctx, gradle, signer, "verify", apk); err != nil {
		return "", err
	}
	return apk, androidapp.CheckPackage(apk)
}

// Build builds from the project's exact SwiftPM pin using local tools only.
// The previous APK stays intact until packaging and runtime verification pass.
func Build(ctx context.Context, project string) (Result, error) {
	if runtime.GOOS != "linux" || runtime.GOARCH != "amd64" {
		return Result{}, fmt.Errorf("Android builds require Linux x86_64")
	}
	var err error
	sdk, override := CandidateSDK(ctx)
	if !override {
		sdk, err = Resolve(project, os.Getenv("BITMEADOW_ANDROID_SDKS"))
		if err != nil {
			return Result{}, err
		}
	}
	version := sdk.Version
	if override {
		pin, err := Selection(project)
		if err != nil {
			return Result{}, err
		}
		version = pin.Version
	}
	var c config
	if err := read(filepath.Join(project, "Android/application.json"), &c); err != nil {
		return Result{}, err
	}
	if !identifier.MatchString(c.Target) || !identifier.MatchString(c.Entry) || !applicationID.MatchString(c.ApplicationID) {
		return Result{}, fmt.Errorf("invalid target, entry or applicationId in Android/application.json")
	}
	sdks, ndk := os.Getenv("BITMEADOW_SWIFT_SDKS"), os.Getenv("ANDROID_NDK_ROOT")
	for _, name := range []string{"BITMEADOW_SWIFT_SDKS", "ANDROID_NDK_ROOT", "ANDROID_HOME", "JAVA_HOME"} {
		if !filepath.IsAbs(os.Getenv(name)) {
			return Result{}, fmt.Errorf("set %s to the installed tool directory", name)
		}
	}
	dir := filepath.Join(project, ".build", "android")
	if candidate := selected(ctx); candidate != nil {
		dir = filepath.Join(candidate.root, "outputs")
	}
	if err := os.MkdirAll(dir, 0755); err != nil {
		return Result{}, err
	}
	work, err := os.MkdirTemp(dir, "build-")
	if err != nil {
		return Result{}, err
	}
	defer os.RemoveAll(work)
	if err := stageApp(ctx, project, work, c, version); err != nil {
		return Result{}, err
	}
	if err := compile(ctx, work, c, sdk, sdks, ndk); err != nil {
		return Result{}, err
	}
	apk, err := assemble(ctx, project, work, sdk, ndk)
	if err != nil {
		return Result{}, err
	}
	file, err := os.Open(apk)
	if err != nil {
		return Result{}, err
	}
	defer file.Close()
	h := sha256.New()
	if _, err := io.Copy(h, file); err != nil {
		return Result{}, err
	}
	dest := filepath.Join(dir, c.Target+"-debug.apk")
	if err := os.Rename(apk, dest); err != nil {
		return Result{}, err
	}
	return Result{dest, c.ApplicationID, sdk.Version, sdk.Revision, fmt.Sprintf("%x", h.Sum(nil))}, nil
}
