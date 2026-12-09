package sdk

import (
	"encoding/json"
	"fmt"
	"io"
	"maps"
	"slices"
	"strconv"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/sdklayout"
	"github.com/nucleus-os/nucleus/collider/internal/swiftpkg"
)

var sdkProducts = []string{"Nucleus", "NucleusEngine", "NucleusFoundation"}

type sdkTarget struct {
	Type         string                       `json:"type"`
	Exclude      []string                     `json:"exclude"`
	Dependencies []map[string]json.RawMessage `json:"dependencies"`
	Resources    []struct {
		Path string                     `json:"path"`
		Rule map[string]json.RawMessage `json:"rule"`
	} `json:"resources"`
	Settings []struct {
		Tool      string `json:"tool"`
		Condition struct {
			Platforms []string `json:"platformNames"`
		} `json:"condition"`
		Kind map[string]struct {
			Value    json.RawMessage `json:"_0"`
			Severity string          `json:"_1"`
		} `json:"kind"`
	} `json:"settings"`
}

func renderTargets(closure swiftpkg.Closure, platform string) ([]string, error) {
	names := slices.Sorted(maps.Keys(closure.Targets))
	targets := make([]string, 0, len(names))
	for _, name := range names {
		var target sdkTarget
		if err := json.Unmarshal(closure.Targets[name], &target); err != nil {
			return nil, fmt.Errorf("decode SDK target %s: %w", name, err)
		}
		source, err := target.render(name, platform)
		if err != nil {
			return nil, fmt.Errorf("render SDK target %s: %w", name, err)
		}
		targets = append(targets, source)
	}
	return targets, nil
}

func (target sdkTarget) render(name, platform string) (string, error) {
	quoted := strconv.Quote(name)
	if target.Type == "system" {
		return ".systemLibrary(name: " + quoted + ")", nil
	}
	if target.Type != "regular" {
		return "", fmt.Errorf("unsupported target type %q", target.Type)
	}
	dependencies, err := swiftpkg.Dependencies(target.Dependencies, platform)
	if err != nil {
		return "", err
	}
	var edges []string
	for _, edge := range dependencies {
		if edge.Package == "" {
			edges = append(edges, ".target(name: "+strconv.Quote(edge.Name)+")")
		} else {
			edges = append(edges, ".product(name: "+strconv.Quote(edge.Name)+", package: "+strconv.Quote(edge.Package)+")")
		}
	}
	isBridge := name == "NucleusSkiaGraphiteBridge" || name == "NucleusTextBackendNative"
	if isBridge {
		binary := "NucleusSkia"
		if platform == "linux" {
			binary = "NucleusSkiaLinux"
		}
		edges = append(edges, ".target(name: "+strconv.Quote(binary)+")")
	}
	args := []string{"name: " + quoted, "dependencies: [" + strings.Join(edges, ", ") + "]"}
	excludes := slices.Clone(target.Exclude)
	if name == "TracyBridge" {
		excludes = append(excludes, "tracy-public")
	}
	if len(excludes) > 0 {
		args = append(args, "exclude: ["+quotedList(excludes)+"]")
	}
	var resources []string
	for _, resource := range target.Resources {
		for rule := range resource.Rule {
			if rule != "process" && rule != "copy" {
				return "", fmt.Errorf("unsupported resource rule %q", rule)
			}
			resources = append(resources, "."+rule+"("+strconv.Quote(resource.Path)+")")
		}
	}
	if len(resources) > 0 {
		args = append(args, "resources: ["+strings.Join(resources, ", ")+"]")
	}
	grouped := make(map[string][]string)
	for _, setting := range target.Settings {
		if allowed := setting.Condition.Platforms; len(allowed) > 0 && !slices.Contains(allowed, platform) {
			continue
		}
		for kind, raw := range setting.Kind {
			if (isBridge || name == "Nucleus") && (kind == "unsafeFlags" || kind == "headerSearchPath") {
				continue
			}
			var value string
			if len(raw.Value) != 0 {
				if err := json.Unmarshal(raw.Value, &value); err != nil {
					return "", fmt.Errorf("setting %s: %w", kind, err)
				}
			}
			expression, err := renderSetting(name, kind, value, raw.Severity)
			if err != nil {
				return "", err
			}
			grouped[setting.Tool] = append(grouped[setting.Tool], expression)
		}
	}
	for _, tool := range []struct{ key, argument string }{
		{"c", "cSettings"}, {"cxx", "cxxSettings"}, {"swift", "swiftSettings"}, {"linker", "linkerSettings"},
	} {
		if values := grouped[tool.key]; len(values) > 0 {
			args = append(args, tool.argument+": ["+strings.Join(values, ", ")+"]")
			delete(grouped, tool.key)
		}
	}
	if len(grouped) != 0 {
		return "", fmt.Errorf("unsupported SwiftPM setting tool")
	}
	return ".target(" + strings.Join(args, ", ") + ")", nil
}

func renderSetting(owner, kind, value, severity string) (string, error) {
	switch kind {
	case "define":
		name, definition, hasValue := strings.Cut(value, "=")
		if hasValue {
			return ".define(" + strconv.Quote(name) + ", to: " + strconv.Quote(definition) + ")", nil
		}
		return ".define(" + strconv.Quote(name) + ")", nil
	case "headerSearchPath":
		if owner == "TracyBridge" {
			return `.headerSearchPath("tracy-public")`, nil
		}
	case "enableUpcomingFeature", "enableExperimentalFeature", "linkedFramework", "linkedLibrary":
		return "." + kind + "(" + strconv.Quote(value) + ")", nil
	case "interoperabilityMode":
		if value == "Cxx" {
			return ".interoperabilityMode(.Cxx)", nil
		}
	case "strictMemorySafety":
		return ".strictMemorySafety()", nil
	case "treatWarning":
		if severity == "" {
			severity = "error"
		}
		if severity == "error" || severity == "warning" {
			return ".treatWarning(" + strconv.Quote(value) + ", as: ." + severity + ")", nil
		}
	case "treatAllWarnings":
		if value == "error" || value == "warning" {
			return ".treatAllWarnings(as: ." + value + ")", nil
		}
	}
	return "", fmt.Errorf("unsupported %s setting %q", kind, value)
}

func quotedList(values []string) string {
	quoted := make([]string, len(values))
	for i, value := range values {
		quoted[i] = strconv.Quote(value)
	}
	return strings.Join(quoted, ", ")
}

// RenderManifest emits the local SDK package manifest from the two verified
// role declarations. Each role selects the targets and settings it evaluates.
func RenderManifest(macOS, linux, resolved io.Reader, output io.Writer) error {
	type resolvedPin struct {
		Identity string `json:"identity"`
		Location string `json:"location"`
		State    struct {
			Version  string `json:"version"`
			Revision string `json:"revision"`
		} `json:"state"`
	}
	var pins struct {
		Pins []resolvedPin `json:"pins"`
	}
	if err := json.NewDecoder(resolved).Decode(&pins); err != nil {
		return err
	}
	var manifest strings.Builder
	manifest.WriteString("// swift-tools-version: 6.4\nimport PackageDescription\n")
	for _, role := range []struct {
		platform string
		input    io.Reader
		binary   string
	}{
		{"macos", macOS, `.binaryTarget(name: "NucleusSkia", path: "` + sdklayout.SkiaXCFramework + `")`},
		{"linux", linux, `.binaryTarget(name: "NucleusSkiaLinux", path: "` + sdklayout.LinuxSkiaBundle + `")`},
	} {
		closure, err := swiftpkg.ResolveClosure(role.input, role.platform, sdkProducts)
		if err != nil {
			return err
		}
		targets, err := renderTargets(closure, role.platform)
		if err != nil {
			return err
		}
		targets = append(targets, role.binary)
		var dependencies []string
		for _, name := range closure.Packages {
			index := slices.IndexFunc(pins.Pins, func(pin resolvedPin) bool { return pin.Identity == name })
			if index < 0 {
				return fmt.Errorf("SDK package %s has no resolved pin", name)
			}
			pin := pins.Pins[index]
			kind, value := "from", pin.State.Version
			if value == "" {
				kind, value = "revision", pin.State.Revision
			}
			dependencies = append(dependencies, ".package(url: "+strconv.Quote(pin.Location)+", "+kind+": "+strconv.Quote(value)+")")
		}
		if role.platform == "macos" {
			manifest.WriteString("#if os(macOS)\n")
		} else {
			manifest.WriteString("#elseif os(Linux)\n")
		}
		fmt.Fprintf(&manifest, "let sdkDependencies: [Package.Dependency] = [%s]\n", strings.Join(dependencies, ", "))
		fmt.Fprintf(&manifest, "let sdkTargets: [Target] = [\n    %s\n]\n", strings.Join(targets, ",\n    "))
	}
	manifest.WriteString("#else\n#error(\"The Nucleus SDK supports macOS and Linux\")\n#endif\n")
	var products []string
	for _, name := range sdkProducts {
		quoted := strconv.Quote(name)
		products = append(products, ".library(name: "+quoted+", targets: ["+quoted+"])")
	}
	fmt.Fprintf(&manifest, "let package = Package(name: \"NucleusSDK\", platforms: [.macOS(\"27\")], products: [%s], dependencies: sdkDependencies, targets: sdkTargets, swiftLanguageModes: [.v6], cxxLanguageStandard: .cxx20)\n", strings.Join(products, ", "))
	_, err := io.WriteString(output, manifest.String())
	return err
}
