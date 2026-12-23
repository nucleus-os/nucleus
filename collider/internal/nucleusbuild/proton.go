package nucleusbuild

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/acquire"
	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/cache"
	"github.com/nucleus-os/nucleus/collider/internal/winlayout"
)

// WindowsTools locates the developer's licensed cross-compilation inputs.
func WindowsTools() (winlayout.Layout, error) {
	root := os.Getenv("NUCLEUS_WINDOWS_ROOT")
	if runtime.GOOS != "linux" || runtime.GOARCH != "amd64" || !filepath.IsAbs(root) {
		return winlayout.Layout{}, fmt.Errorf("on Linux x86_64 set NUCLEUS_WINDOWS_ROOT to the absolute Windows cross toolchain directory")
	}
	layout := winlayout.Cross(root)
	for _, path := range append(append(layout.Headers(), layout.Libraries()...), layout.Resources) {
		if info, err := os.Stat(path); err != nil || !info.IsDir() {
			return winlayout.Layout{}, fmt.Errorf("Windows cross toolchain missing %s", path)
		}
	}
	for _, name := range []string{"swift", "swiftc", "lld-link"} {
		if _, err := exec.LookPath(name); err != nil {
			return winlayout.Layout{}, err
		}
	}
	return layout, nil
}

// Read the binary declaration and system link order from the selected Git
// object. SwiftPM evaluates #if os(Windows) for its Linux manifest host.
func windowsAsset(manifest string, pin Pin) (string, []string, error) {
	_, section, ok := strings.Cut(manifest, "#elseif os(Windows)")
	section, _, _ = strings.Cut(section, "#else")
	url := source + "/releases/download/" + pin.Version + "/NucleusWindows.xcframework.zip"
	target := regexp.MustCompile(`\.binaryTarget\(name: "NucleusWindows", url: "([^"]+)", checksum: "([a-f0-9]{64})"\)`).FindStringSubmatch(section)
	if !ok || target == nil || target[1] != url {
		return "", nil, fmt.Errorf("no verified Windows binary in SDK %s", pin.Version)
	}
	var flags []string
	for _, m := range regexp.MustCompile(`\.linkedLibrary\("([a-zA-Z0-9_]+)"\)`).FindAllStringSubmatch(section, -1) {
		flags = append(flags, "-l"+m[1])
	}
	if len(flags) == 0 {
		return "", nil, fmt.Errorf("missing Windows system libraries in SDK %s", pin.Version)
	}
	return target[2], flags, nil
}

func windowsSources(description []byte, product string) (string, []string, error) {
	var pkg struct {
		Products []struct {
			Name    string
			Targets []string
		}
		Targets []struct {
			Name, Path string
			Sources    []string
		}
	}
	if err := json.Unmarshal(description, &pkg); err != nil {
		return "", nil, err
	}
	for _, p := range pkg.Products {
		if p.Name != product || len(p.Targets) != 1 {
			continue
		}
		for _, t := range pkg.Targets {
			if t.Name != p.Targets[0] || !identifier.MatchString(t.Name) || t.Path != "Sources/"+t.Name || len(t.Sources) == 0 {
				continue
			}
			var files []string
			for _, file := range t.Sources {
				if !filepath.IsLocal(file) || filepath.Ext(file) != ".swift" {
					return "", nil, fmt.Errorf("invalid Swift source %s", file)
				}
				files = append(files, filepath.Join(t.Path, file))
			}
			return t.Name, files, nil
		}
	}
	return "", nil, fmt.Errorf("Windows cross builds require one Swift executable target under Sources")
}

// BuildProton builds a Windows executable with the project's locked binary
// SDK. Only the application, never the licensed toolchain, is staged.
func BuildProton(ctx context.Context, project, requested string) (Desktop, error) {
	layout, err := WindowsTools()
	if err != nil {
		return Desktop{}, err
	}
	pin, err := Selection(project)
	if err != nil {
		return Desktop{}, err
	}
	desc, err := run(ctx, project, "swift", "package", "--disable-automatic-resolution", "describe", "--type", "json")
	if err != nil {
		return Desktop{}, err
	}
	product, err := executableProduct(desc, requested)
	if err != nil {
		return Desktop{}, err
	}
	target, files, err := windowsSources(desc, product)
	if err != nil {
		return Desktop{}, err
	}
	pkg, err := run(ctx, project, "swift", "package", "dump-package")
	if err != nil {
		return Desktop{}, err
	}
	if err := validateTarget(pkg, target, pin.Version); err != nil {
		return Desktop{}, err
	}
	root, err := os.UserCacheDir()
	if err != nil {
		return Desktop{}, err
	}
	root = filepath.Join(root, "nucleus-windows")
	git := cache.At(filepath.Join(root, "git"))
	manifest, err := releaseDescriptor(ctx, project, pin, &git, "Package.swift")
	if err != nil {
		return Desktop{}, err
	}
	sum, flags, err := windowsAsset(string(manifest), pin)
	if err != nil {
		return Desktop{}, err
	}
	url := source + "/releases/download/" + pin.Version + "/NucleusWindows.xcframework.zip"
	asset, err := acquire.FetchIn(ctx, cache.At(filepath.Join(root, "downloads")), url, sum)
	if err != nil {
		return Desktop{}, err
	}
	defer asset.Release()
	work, err := os.MkdirTemp("", "nucleus-windows-")
	if err != nil {
		return Desktop{}, err
	}
	defer os.RemoveAll(work)
	if err := archive.Unzip(asset.Path, filepath.Join(work, "sdk")); err != nil {
		return Desktop{}, err
	}
	slice := filepath.Join(work, "sdk", "NucleusWindows.xcframework", "windows-x86_64")
	link := filepath.Join(slice, "link")
	bin := filepath.Join(project, ".build", "nucleus-windows", product)
	if err := os.MkdirAll(bin, 0755); err != nil {
		return Desktop{}, err
	}
	exe := filepath.Join(bin, product+".exe")
	args := append(layout.SwiftFlags(), "-swift-version", "6", "-parse-as-library", "-module-name", target, "-I", slice, "-L", link)
	args = append(args, flags...)
	args = append(args, "-lNucleusWindows", "-module-cache-path", filepath.Join(work, "modules"), "-o", exe)
	cmd := exec.CommandContext(ctx, "swiftc", append(args, files...)...)
	cmd.Dir = project
	cmd.Env = append(os.Environ(), "INCLUDE="+strings.Join(layout.Headers(), ";"), "LIB="+strings.Join(layout.Libraries(), ";"))
	cmd.Stdout, cmd.Stderr = os.Stderr, os.Stderr
	if err := cmd.Run(); err != nil {
		return Desktop{}, fmt.Errorf("compile Windows application: %w", err)
	}
	data, err := os.ReadFile(filepath.Join(link, "icudtl.dat"))
	if err != nil {
		return Desktop{}, err
	}
	if err := os.WriteFile(filepath.Join(bin, "icudtl.dat"), data, 0644); err != nil {
		return Desktop{}, err
	}
	return Desktop{"windows", product, exe, pin.Version, pin.Revision}, nil
}
