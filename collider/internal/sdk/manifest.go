package sdk

import (
	"fmt"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/framework"
)

// Products are the SDK's libraries.
var Products = []string{"Nucleus", "NucleusEngine", "NucleusFoundation"}

// closure is the declarations of the Nucleus modules roots reach on
// platform, lowest first, and the third-party packages they import.
func closure(graph framework.Graph, platform framework.Platform, roots []string) ([]framework.Module, []framework.Package, error) {
	var modules []framework.Module
	var packages []framework.Package
	for _, name := range graph.Closure(roots, platform) {
		module := graph.Module(name)
		if module.Package == "" {
			modules = append(modules, module)
			continue
		}
		index := slices.IndexFunc(framework.Packages, func(pkg framework.Package) bool { return pkg.Name == module.Package })
		if index < 0 {
			return nil, nil, fmt.Errorf("%s comes from undeclared package %s", name, module.Package)
		}
		if !slices.Contains(packages, framework.Packages[index]) {
			packages = append(packages, framework.Packages[index])
		}
	}
	return modules, packages, nil
}

// render declares a module as a SwiftPM target on platform. Only a root
// package's targets may carry linker flags SwiftPM has no setting for.
func render(graph framework.Graph, module framework.Module, platform framework.Platform, root bool) (string, error) {
	quoted := strconv.Quote(module.Name)
	if module.Kind == framework.SystemLibrary {
		// SwiftPM reads the package's compiler and linker flags, which
		// locate headers outside the default search path (libdrm's).
		if module.PkgConfig != "" {
			return ".systemLibrary(name: " + quoted + ", pkgConfig: " + strconv.Quote(module.PkgConfig) + ")", nil
		}
		return ".systemLibrary(name: " + quoted + ")", nil
	}
	if module.Kind != framework.Library && module.Kind != framework.CLibrary {
		return "", fmt.Errorf("%s: the SDK carries only libraries", module.Name)
	}
	var edges []string
	for _, imported := range module.Imports {
		if !slices.Contains(imported.Platforms, platform) && len(imported.Platforms) > 0 {
			continue
		}
		dependency := graph.Module(imported.Name)
		if dependency.Package == "" {
			edges = append(edges, ".target(name: "+strconv.Quote(dependency.Name)+")")
		} else {
			edges = append(edges, ".product(name: "+strconv.Quote(dependency.Name)+", package: "+strconv.Quote(dependency.Package)+")")
		}
	}
	// The SDK links Skia through its binary target; a root package links
	// Skia's archives itself, so it has no such target.
	if module.Unit == framework.SkiaUnit && !root {
		binary := "NucleusSkia"
		if platform == framework.Linux {
			binary = "NucleusSkiaLinux"
		}
		edges = append(edges, ".target(name: "+strconv.Quote(binary)+")")
	}
	args := []string{"name: " + quoted, "dependencies: [" + strings.Join(edges, ", ") + "]"}
	excludes := values(module.Exclude, platform)
	if module.Name == "TracyBridge" {
		excludes = append(excludes, "tracy-public")
	}
	if len(excludes) > 0 {
		args = append(args, "exclude: ["+quotedList(excludes)+"]")
	}
	if len(module.Sources) > 0 {
		args = append(args, "sources: ["+quotedList(module.Sources)+"]")
	}
	if module.PublicHeaders != "" {
		args = append(args, "publicHeadersPath: "+strconv.Quote(module.PublicHeaders))
	}
	if len(module.Resources) > 0 {
		var resources []string
		for _, resource := range module.Resources {
			resources = append(resources, ".process("+strconv.Quote(resource)+")")
		}
		args = append(args, "resources: ["+strings.Join(resources, ", ")+"]")
	}
	var c, swift, linker, unsafe []string
	for _, define := range values(module.Defines, platform) {
		c = append(c, renderDefine(define))
	}
	for _, directory := range module.HeaderSearch {
		if module.Name == "TracyBridge" {
			directory = "tracy-public"
		}
		c = append(c, ".headerSearchPath("+strconv.Quote(directory)+")")
	}
	if module.Kind == framework.Library {
		for _, feature := range module.Upcoming {
			swift = append(swift, ".enableUpcomingFeature("+strconv.Quote(feature)+")")
		}
		for _, feature := range module.Experimental {
			swift = append(swift, ".enableExperimentalFeature("+strconv.Quote(feature)+")")
		}
		for _, define := range values(module.SwiftDefines, platform) {
			swift = append(swift, renderDefine(define))
		}
		if module.Cxx {
			swift = append(swift, ".interoperabilityMode(.Cxx)")
		}
		swift = append(swift, ".strictMemorySafety()", ".treatAllWarnings(as: .error)", `.treatWarning("StrictLanguageFeatures", as: .error)`)
	}
	flags := values(module.Link, platform)
	if root && module.Unit == framework.SkiaUnit && module.Name == "NucleusSkiaGraphiteBridge" {
		flags = append(flags, framework.SkiaPackageLink()...)
	}
	// The SDK's Skia binary carries Skia alone; its clients link the system
	// libraries Skia calls.
	if !root && module.Name == "NucleusSkiaGraphiteBridge" {
		flags = append(flags, framework.SkiaSystemLink(platform)...)
	}
	for i := 0; i < len(flags); i++ {
		switch {
		case flags[i] == "-Xlinker" && i+1 < len(flags) && root:
			unsafe = append(unsafe, flags[i], flags[i+1])
			i++
		case flags[i] == "-framework" && i+1 < len(flags):
			linker = append(linker, ".linkedFramework("+strconv.Quote(flags[i+1])+")")
			i++
		case strings.HasPrefix(flags[i], "-l"):
			linker = append(linker, ".linkedLibrary("+strconv.Quote(strings.TrimPrefix(flags[i], "-l"))+")")
		case root:
			unsafe = append(unsafe, flags[i])
		default:
			return "", fmt.Errorf("%s: SwiftPM cannot carry linker flag %q in a dependency", module.Name, flags[i])
		}
	}
	if len(unsafe) > 0 {
		linker = append(linker, ".unsafeFlags(["+quotedList(unsafe)+"])")
	}
	for _, group := range []struct {
		argument string
		values   []string
	}{{"cSettings", c}, {"cxxSettings", c}, {"swiftSettings", swift}, {"linkerSettings", linker}} {
		if len(group.values) > 0 {
			args = append(args, group.argument+": ["+strings.Join(group.values, ", ")+"]")
		}
	}
	if len(module.Plugins) > 0 {
		var plugins []string
		for _, plugin := range module.Plugins {
			plugins = append(plugins, ".plugin(name: "+strconv.Quote(plugin.Name)+", package: "+strconv.Quote(plugin.Package)+")")
		}
		args = append(args, "plugins: ["+strings.Join(plugins, ", ")+"]")
	}
	return ".target(" + strings.Join(args, ", ") + ")", nil
}

// dependency declares a package: a remote one at exactly its pinned
// release, and a local one at its checkout in workspace.
func dependency(pkg framework.Package, workspace string) string {
	if pkg.Local != "" {
		return ".package(name: " + strconv.Quote(pkg.Name) + ", path: " + strconv.Quote(filepath.Join(workspace, pkg.Local)) + ")"
	}
	return ".package(url: " + strconv.Quote(pkg.URL) + ", exact: " + strconv.Quote(pkg.Version) + ")"
}

// RootPackage renders the manifest of a package that builds roots on
// platform as the library product, with its local packages read from
// workspace.
func RootPackage(graph framework.Graph, platform framework.Platform, roots []string, product, workspace string) (string, error) {
	modules, packages, err := closure(graph, platform, roots)
	if err != nil {
		return "", err
	}
	var targets, dependencies []string
	for _, module := range modules {
		target, err := render(graph, module, platform, true)
		if err != nil {
			return "", err
		}
		targets = append(targets, target)
	}
	for _, pkg := range packages {
		dependencies = append(dependencies, dependency(pkg, workspace))
	}
	return fmt.Sprintf("// swift-tools-version: 6.4\nimport PackageDescription\n\nlet package = Package(\n    name: %q,\n    products: [.library(name: %q, type: .dynamic, targets: [%s])],\n    dependencies: [%s],\n    targets: [\n        %s\n    ],\n    swiftLanguageModes: [.v6],\n    cxxLanguageStandard: .cxx20\n)\n",
		product, product, quotedList(roots), strings.Join(dependencies, ", "), strings.Join(targets, ",\n        ")), nil
}

func values(settings []framework.Setting, platform framework.Platform) []string {
	var flags []string
	for _, setting := range settings {
		if len(setting.Platforms) == 0 || slices.Contains(setting.Platforms, platform) {
			flags = append(flags, setting.Values...)
		}
	}
	return flags
}

func renderDefine(define string) string {
	name, value, hasValue := strings.Cut(define, "=")
	if hasValue {
		return ".define(" + strconv.Quote(name) + ", to: " + strconv.Quote(value) + ")"
	}
	return ".define(" + strconv.Quote(name) + ")"
}

func quotedList(values []string) string {
	quoted := make([]string, len(values))
	for i, value := range values {
		quoted[i] = strconv.Quote(value)
	}
	return strings.Join(quoted, ", ")
}

// Section renders one platform's part of the SDK manifest: the packages
// and targets its SwiftPM evaluates, from Collider's declarations, with
// binary as the native binary target.
func Section(graph framework.Graph, platform framework.Platform, binary string) (string, error) {
	modules, packages, err := closure(graph, platform, Products)
	if err != nil {
		return "", err
	}
	var targets []string
	for _, module := range modules {
		target, err := render(graph, module, platform, false)
		if err != nil {
			return "", err
		}
		targets = append(targets, target)
	}
	targets = append(targets, binary)
	var dependencies []string
	for _, pkg := range packages {
		if pkg.Local != "" {
			return "", fmt.Errorf("the SDK cannot carry %s, a package the repository checks out", pkg.Name)
		}
		dependencies = append(dependencies, dependency(pkg, ""))
	}
	return fmt.Sprintf("let sdkDependencies: [Package.Dependency] = [%s]\nlet sdkTargets: [Target] = [\n    %s\n]\n",
		strings.Join(dependencies, ", "), strings.Join(targets, ",\n    ")), nil
}

// A Part is one platform's section of a manifest, under its os() condition.
type Part struct {
	OS      string
	Section string
}

// Manifest joins platform sections into the SDK package manifest: each
// platform evaluates only its own section, so it reads only its own targets
// and downloads only its own binary.
func Manifest(parts []Part) string {
	var manifest strings.Builder
	manifest.WriteString("// swift-tools-version: 6.4\nimport PackageDescription\n")
	var supported []string
	for index, part := range parts {
		keyword := "#elseif"
		if index == 0 {
			keyword = "#if"
		}
		fmt.Fprintf(&manifest, "%s os(%s)\n%s", keyword, part.OS, part.Section)
		supported = append(supported, part.OS)
	}
	fmt.Fprintf(&manifest, "#else\n#error(%s)\n#endif\n", strconv.Quote("This Nucleus SDK supports "+strings.Join(supported, " and ")))
	var products []string
	for _, name := range Products {
		quoted := strconv.Quote(name)
		products = append(products, ".library(name: "+quoted+", targets: ["+quoted+"])")
	}
	fmt.Fprintf(&manifest, "let package = Package(name: \"NucleusSDK\", platforms: [.macOS(\"27\")], products: [%s], dependencies: sdkDependencies, targets: sdkTargets, swiftLanguageModes: [.v6], cxxLanguageStandard: .cxx20)\n", strings.Join(products, ", "))
	return manifest.String()
}
