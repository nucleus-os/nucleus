package bitmeadowbuild

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
)

// Desktop identifies the SwiftPM executable and its locked SDK.
// Configuration is SwiftPM's, debug or release, where the build has one.
type Desktop struct {
	Platform      string `json:"platform"`
	Product       string `json:"product"`
	Executable    string `json:"executable"`
	SDK           string `json:"sdk"`
	Revision      string `json:"revision"`
	Configuration string `json:"configuration,omitempty"`
}

// Configurations are the builds SwiftPM makes: debug, its default, which
// compiles soonest, and release, which is optimized.
var Configurations = []string{"debug", "release"}

// NativePlatform names the CLI's desktop host.
func NativePlatform() string {
	if runtime.GOOS == "darwin" {
		return "macos"
	}
	return runtime.GOOS
}

func executableProduct(description []byte, requested string) (string, error) {
	var pkg struct {
		Products []struct {
			Name string
			Type map[string]json.RawMessage
		}
	}
	if err := json.Unmarshal(description, &pkg); err != nil {
		return "", err
	}
	var names []string
	for _, product := range pkg.Products {
		if _, ok := product.Type["executable"]; !ok {
			continue
		}
		name := product.Name
		if !filepath.IsLocal(name) || filepath.Base(name) != name || name == "." || strings.HasPrefix(name, "-") {
			return "", fmt.Errorf("invalid executable product %q", name)
		}
		if requested == name {
			return name, nil
		}
		names = append(names, name)
	}
	if len(names) == 0 {
		return "", fmt.Errorf("Package.swift declares no executable product")
	}
	if requested == "" && len(names) == 1 {
		return names[0], nil
	}
	return "", fmt.Errorf("select an executable with --product from %s", strings.Join(names, ", "))
}

// BuildDesktop builds one product in a configuration without changing the
// project's selection.
func BuildDesktop(ctx context.Context, project, requested, configuration string) (Desktop, error) {
	if !slices.Contains(Configurations, configuration) {
		return Desktop{}, fmt.Errorf("--configuration is %s, not %q", strings.Join(Configurations, " or "), configuration)
	}
	pin, err := Effective(ctx, project)
	if err != nil {
		return Desktop{}, err
	}
	if c := selected(ctx); c != nil {
		if err := c.resolve(ctx, project); err != nil {
			return Desktop{}, err
		}
		project = c.app
	}
	description, err := swiftPM(ctx, project, "package", "describe", "--type", "json")
	if err != nil {
		return Desktop{}, err
	}
	product, err := executableProduct(description, requested)
	if err != nil {
		return Desktop{}, err
	}
	args := []string{"--product", product, "--configuration", configuration}
	if _, err := swiftPM(ctx, project, "build", args...); err != nil {
		return Desktop{}, err
	}
	out, err := swiftPM(ctx, project, "build", append(args, "--show-bin-path")...)
	if err != nil {
		return Desktop{}, err
	}
	dir := strings.TrimSpace(string(out))
	if !filepath.IsAbs(dir) {
		return Desktop{}, fmt.Errorf("SwiftPM returned an invalid products directory %q", dir)
	}
	path := filepath.Join(dir, product)
	if runtime.GOOS == "windows" {
		path += ".exe"
	}
	if info, err := os.Stat(path); err != nil || !info.Mode().IsRegular() {
		return Desktop{}, fmt.Errorf("SwiftPM did not produce %s", path)
	}
	return Desktop{NativePlatform(), product, path, pin.Version, pin.Revision, configuration}, nil
}
