package sdk

import (
	"fmt"
	"slices"
	"strconv"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/framework"
)

const manifestHeader = "// swift-tools-version: 6.4.4\nimport PackageDescription\n"
const nativePlatforms = `platforms: [.macOS("27")]`

// Products selects only library products among the target's build roots.
func Products(graph framework.Graph, platform framework.Platform) []string {
	roots := graph.Roots(platform)
	var names []string
	for _, product := range graph.Products {
		if slices.Contains(roots, product.Name) {
			names = append(names, product.Name)
		}
	}
	return names
}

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
		pkg, ok := graph.Package(module.Package)
		if !ok {
			return nil, nil, fmt.Errorf("%s comes from undeclared package %s", name, module.Package)
		}
		if !slices.Contains(packages, pkg) {
			packages = append(packages, pkg)
		}
	}
	return modules, packages, nil
}

// render declares a module as a SwiftPM target on platform. Only a root
// package's targets may carry linker flags SwiftPM has no setting for.
func render(graph framework.Graph, module framework.Module, platform framework.Platform, root, evolution bool) (string, error) {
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
		} else if !root {
			edges = append(edges, ".product(name: "+strconv.Quote(dependency.Name)+", package: "+strconv.Quote(dependency.Package)+")")
		}
	}
	// The documentation's sources link Skia through a binary target; a root
	// package links Skia's archives itself, so it has no such target.
	if module.Unit == framework.SkiaUnit && !root {
		edges = append(edges, ".target(name: "+strconv.Quote(Skia.Target)+")")
	}
	args := []string{"name: " + quoted, "dependencies: [" + strings.Join(edges, ", ") + "]"}
	var excludes []string
	if platform != framework.Android {
		excludes = values(module.Exclude, platform)
	}
	upstream := module.Checkout != (framework.Checkout{})
	if upstream {
		excludes = append(excludes, included(module.Checkout))
	}
	if len(excludes) > 0 {
		args = append(args, "exclude: ["+QuotedList(excludes)+"]")
	}
	if module.PublicHeaders != "" {
		args = append(args, "publicHeadersPath: "+strconv.Quote(module.PublicHeaders))
	}
	var c, swift, linker, unsafe []string
	for _, define := range values(module.Defines, platform) {
		c = append(c, renderDefine(define))
	}
	if upstream {
		c = append(c, ".headerSearchPath("+strconv.Quote(included(module.Checkout))+")")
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
		if evolution {
			flags := []string{"-enable-library-evolution"}
			if module.Public {
				flags = append(flags, "-emit-module-interface")
			}
			swift = append(swift, ".unsafeFlags(["+QuotedList(flags)+"])")
		}
		if root && platform == framework.Android && module.AndroidEntry != "" {
			// Android enters through JNI. Give each linked @main its own symbol.
			swift = append(swift, ".unsafeFlags([\"-Xfrontend\", \"-entry-point-function-name\", \"-Xfrontend\", "+strconv.Quote(module.Name+"_main")+"])")
		}
		if module.Cxx {
			swift = append(swift, ".interoperabilityMode(.Cxx)")
		}
		swift = append(swift, ".strictMemorySafety()", ".treatAllWarnings(as: .error)", `.treatWarning("StrictLanguageFeatures", as: .error)`)
	}
	flags := values(module.Link, platform)
	if root && module.Unit == framework.SkiaUnit && module.Name == "SkiaGraphiteBridge" {
		flags = append(flags, framework.SkiaPackageLink()...)
	}
	// That binary carries Skia alone; its clients link the system libraries
	// Skia calls.
	if !root && module.Name == "SkiaGraphiteBridge" {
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
		linker = append(linker, ".unsafeFlags(["+QuotedList(unsafe)+"])")
	}
	cxx := c
	if module.Kind == framework.CLibrary && len(module.Flags) != 0 {
		cxx = append(cxx, ".unsafeFlags(["+QuotedList(module.Flags)+"])")
	}
	for _, group := range []struct {
		argument string
		values   []string
	}{{"cSettings", c}, {"cxxSettings", cxx}, {"swiftSettings", swift}, {"linkerSettings", linker}} {
		if len(group.values) > 0 {
			args = append(args, group.argument+": ["+strings.Join(group.values, ", ")+"]")
		}
	}
	return ".target(" + strings.Join(args, ", ") + ")", nil
}

func dependency(pkg framework.Package) string {
	return ".package(url: " + strconv.Quote(pkg.URL) + ", exact: " + strconv.Quote(pkg.Version) + ")"
}

// RootPackage links prebuilt Android bindings supplied by Collider. The
// application package has no plugin or network resolution step.
func RootPackage(graph framework.Graph, platform framework.Platform, roots []string, product string, static bool) (string, error) {
	modules, packages, err := closure(graph, platform, roots)
	if err != nil {
		return "", err
	}
	kind := ".dynamic"
	var evolving []string
	if static {
		kind = ".static"
		public := slices.DeleteFunc(slices.Clone(roots), func(root string) bool { return !graph.Module(root).Public })
		evolving = graph.Closure(public, platform)
	}
	var targets []string
	for _, module := range modules {
		target, err := render(graph, module, platform, true, slices.Contains(evolving, module.Name))
		if err != nil {
			return "", err
		}
		targets = append(targets, target)
	}
	for _, pkg := range packages {
		if pkg.Name != "swift-java" {
			return "", fmt.Errorf("no prebuilt Android dependency for %s", pkg.Name)
		}
	}
	return fmt.Sprintf(manifestHeader+"\nlet package = Package(\n    name: %q,\n    products: [.library(name: %q, type: %s, targets: [%s])],\n    dependencies: [],\n    targets: [\n        %s\n    ],\n    swiftLanguageModes: [.v6],\n    cxxLanguageStandard: .cxx20\n)\n",
		product, product, kind, QuotedList(roots), strings.Join(targets, ",\n        ")), nil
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

// QuotedList renders Swift string literals in manifest order.
func QuotedList(values []string) string {
	quoted := make([]string, len(values))
	for i, value := range values {
		quoted[i] = strconv.Quote(value)
	}
	return strings.Join(quoted, ", ")
}

// section renders a platform's SDK as source targets: the packages and
// targets its SwiftPM evaluates, from Collider's declarations, beside the
// Skia binary they link.
func section(graph framework.Graph, platform Platform) (string, error) {
	roots := Products(graph, platform.Platform)
	modules, packages, err := closure(graph, platform.Platform, roots)
	if err != nil {
		return "", err
	}
	var targets []string
	for _, module := range modules {
		target, err := render(graph, module, platform.Platform, false, false)
		if err != nil {
			return "", err
		}
		targets = append(targets, target)
	}
	targets = append(targets, platform.LocalBinary())
	var dependencies []string
	for _, pkg := range packages {
		if pkg.Local != "" {
			return "", fmt.Errorf("the SDK cannot carry %s, a package the repository checks out", pkg.Name)
		}
		dependencies = append(dependencies, dependency(pkg))
	}
	var products []string
	for _, name := range roots {
		quoted := strconv.Quote(name)
		products = append(products, ".library(name: "+quoted+", targets: ["+quoted+"])")
	}
	return fmt.Sprintf("let sdkProducts: [Product] = [%s]\nlet sdkDependencies: [Package.Dependency] = [%s]\nlet sdkTargets: [Target] = [\n    %s\n]\n",
		strings.Join(products, ", "), strings.Join(dependencies, ", "), strings.Join(targets, ",\n    ")), nil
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
	manifest.WriteString(manifestHeader)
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
	manifest.WriteString("let package = Package(name: \"NucleusSDK\", " + nativePlatforms + ", products: sdkProducts, dependencies: sdkDependencies, targets: sdkTargets, swiftLanguageModes: [.v6], cxxLanguageStandard: .cxx20)\n")
	return manifest.String()
}
