// Package docc builds the SDK's API documentation site from the macOS
// slice of the SDK, as a consumer of the published package sees it.
package docc

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"maps"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/macroot"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdkrepo"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/docc"

const sdkURL = "https://github.com/nucleus-os/nucleus-sdk"

// VersionPlaceholder stands for the release version in the site's hosting
// path. Release assembly replaces it in HTML, so it must appear nowhere else.
const VersionPlaceholder = "NUCLEUS-SDK-VERSION"

const hostingBasePath = "nucleus-sdk/" + VersionPlaceholder

// Site builds the documentation of every module the SDK's products reach
// through @_exported imports on macOS, merges it under one landing page, and
// writes the static site as a deterministic tar.
func Site(name, slice string) task.Task {
	return task.Task{
		Name:    name,
		Role:    role.MacOS,
		Needs:   []string{slice},
		Recipe:  recipe,
		Outputs: []string{"site"},
		Tools:   []string{"swift"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			pkg, err := env.Digest(slice, "package")
			return identity.Inputs{Arguments: []string{sdkURL, hostingBasePath}, Consumed: map[string]string{"package": pkg}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			snapshot, err := env.Fetch(ctx, slice, "package")
			if err != nil {
				return nil, err
			}
			repository := filepath.Join(directory, "sdk")
			if _, err := sdkrepo.Materialize(ctx, snapshot, repository); err != nil {
				return nil, err
			}
			sources := filepath.Join(directory, "package")
			if err := archive.Extract(snapshot, sources); err != nil {
				return nil, err
			}
			// DocC sorts the keys of the JSON it writes only when it pretty-prints
			// it; otherwise every build orders them differently.
			variables := []string{"PATH=/usr/bin:/bin", "HOME=" + directory, "DOCC_JSON_PRETTYPRINT=YES"}
			if developer, ok := os.LookupEnv("DEVELOPER_DIR"); ok {
				variables = append(variables, "DEVELOPER_DIR="+developer)
			}
			// The host's launchers find SwiftPM and DocC in the selected Xcode.
			swift, docc := []string{"/usr/bin/swift"}, []string{"/usr/bin/xcrun", "docc"}
			var root *process.Root
			var unsandboxed []string
			if env.Confined {
				// SwiftPM and DocC run by path inside the action's root.
				// SwiftPM compiles a manifest in a sandbox of its own, which
				// cannot be applied inside the root's, and starts Git by
				// name alone.
				xcode, err := macroot.Selected()
				if err != nil {
					return nil, err
				}
				if root, variables, err = xcode.Action(directory); err != nil {
					return nil, err
				}
				variables = append(variables, "DOCC_JSON_PRETTYPRINT=YES")
				for name, tool := range map[string]*[]string{"swift": &swift, "docc": &docc} {
					path, err := xcode.Tool(name)
					if err != nil {
						return nil, err
					}
					*tool = []string{path}
				}
				unsandboxed = []string{"--disable-sandbox"}
			}
			command := func(dir string, tool []string, args ...string) process.Command {
				return process.Command{Path: tool[0], Args: append(slices.Clone(tool[1:]), args...), Dir: dir, Env: variables, Isolated: root != nil, Root: root}
			}
			packaged := func(args ...string) []string {
				return append(append([]string{"package"}, unsandboxed...), args...)
			}
			dump := command(sources, swift, packaged("dump-package")...).Exec()
			manifest, err := dump.Output()
			if err != nil {
				return nil, fmt.Errorf("read the SDK manifest: %w", err)
			}
			sdk, err := readPackage(manifest, sources)
			if err != nil {
				return nil, err
			}
			modules, err := sdk.documented()
			if err != nil {
				return nil, err
			}
			order, err := sdk.conversionOrder(modules)
			if err != nil {
				return nil, err
			}

			host := filepath.Join(directory, "host")
			graphs := filepath.Join(directory, "symbol-graphs")
			archives := filepath.Join(directory, "archives")
			site := filepath.Join(directory, "site")
			for _, path := range []string{filepath.Join(host, "Sources", "DocsHost"), graphs, archives} {
				if err := os.MkdirAll(path, 0755); err != nil {
					return nil, err
				}
			}
			if err := os.WriteFile(filepath.Join(host, "Package.swift"), []byte(hostManifest(sdk.products)), 0644); err != nil {
				return nil, err
			}
			if err := os.WriteFile(filepath.Join(host, "Sources", "DocsHost", "DocsHost.swift"), nil, 0644); err != nil {
				return nil, err
			}
			state := filepath.Join(directory, "swiftpm-state")
			isolation := []string{"--security-path", filepath.Join(state, "security"), "--cache-path", filepath.Join(state, "cache")}
			mirror := (&url.URL{Scheme: "file", Path: filepath.Join(repository, "nucleus-sdk.git")}).String()
			build := append(append([]string{"build"}, unsandboxed...), "--disable-dependency-cache")
			actions := []task.Action{
				{Name: name + ".mirror", Command: command(host, swift, packaged("config", "set-mirror", "--original", sdkURL, "--mirror", mirror)...)},
				{
					Name: name + ".symbols", After: []string{name + ".mirror"}, Exclusive: true,
					Command: command(host, swift, append(append(build, isolation...),
						"-Xswiftc", "-emit-symbol-graph", "-Xswiftc", "-emit-symbol-graph-dir", "-Xswiftc", graphs)...),
				},
				{
					Name: name + ".graphs", After: []string{name + ".symbols"},
					Func: func(ctx context.Context, log io.Writer) error {
						return sortGraphs(graphs, filepath.Join(directory, "module-graphs"), order, log)
					},
				},
			}
			previous := name + ".graphs"
			for _, module := range order {
				arguments := []string{"convert"}
				if catalog := sdk.catalog(module); catalog != "" {
					arguments = append(arguments, catalog)
				}
				arguments = append(arguments,
					"--additional-symbol-graph-dir", filepath.Join(directory, "module-graphs", module),
					"--fallback-display-name", module,
					"--fallback-bundle-identifier", "org.nucleus-os."+module,
					"--output-path", filepath.Join(archives, module+".doccarchive"),
					"--enable-experimental-external-link-support")
				for _, dependency := range sdk.transitive(module) {
					if modules[dependency] {
						arguments = append(arguments, "--dependency", filepath.Join(archives, dependency+".doccarchive"))
					}
				}
				step := name + ".convert." + module
				actions = append(actions, task.Action{Name: step, After: []string{previous}, Command: command(directory, docc, arguments...)})
				previous = step
			}
			merged := filepath.Join(directory, "NucleusSDK.doccarchive")
			merge := []string{"merge"}
			for _, module := range slices.Sorted(maps.Keys(modules)) {
				merge = append(merge, filepath.Join(archives, module+".doccarchive"))
			}
			merge = append(merge, "--output-path", merged, "--synthesized-landing-page-name", "Nucleus SDK", "--synthesized-landing-page-kind", "SDK")
			actions = append(actions,
				task.Action{Name: name + ".merge", After: []string{previous}, Command: command(directory, docc, merge...)},
				task.Action{
					Name: name + ".site", After: []string{name + ".merge"},
					Command: command(directory, docc, "process-archive", "transform-for-static-hosting", merged,
						"--output-path", site, "--hosting-base-path", hostingBasePath),
				},
			)
			if err := env.Execute(ctx, actions); err != nil {
				return nil, err
			}
			// These index the archive for DocC's own cross-archive linking, which
			// the hosted site never performs, and DocC numbers their entries in
			// hash order.
			for _, index := range []string{"link-hierarchy.json", "linkable-entities.json"} {
				if err := os.Remove(filepath.Join(site, index)); err != nil {
					return nil, err
				}
			}
			if err := validateSite(site, modules); err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "site.tar")
			return map[string]string{"site": output}, archive.Write(site, output)
		},
	}
}

// pkg is the SDK package as its manifest declares it on macOS.
type pkg struct {
	root     string
	products []string
	// facades are the targets the products name directly.
	facades []string
	paths   map[string]string
	// dependencies are each target's in-package dependencies on macOS.
	dependencies map[string][]string
}

func readPackage(manifest []byte, root string) (pkg, error) {
	var dump struct {
		Products []struct {
			Name    string   `json:"name"`
			Targets []string `json:"targets"`
		} `json:"products"`
		Targets []struct {
			Name         string                       `json:"name"`
			Path         *string                      `json:"path"`
			Dependencies []map[string]json.RawMessage `json:"dependencies"`
		} `json:"targets"`
	}
	if err := json.Unmarshal(manifest, &dump); err != nil {
		return pkg{}, fmt.Errorf("decode the SDK manifest: %w", err)
	}
	result := pkg{root: root, paths: map[string]string{}, dependencies: map[string][]string{}}
	for _, product := range dump.Products {
		result.products = append(result.products, product.Name)
		result.facades = append(result.facades, product.Targets...)
	}
	for _, target := range dump.Targets {
		path := filepath.Join("Sources", target.Name)
		if target.Path != nil {
			path = *target.Path
		}
		result.paths[target.Name] = filepath.Join(root, path)
		edges, err := dependencies(target.Dependencies, "macos")
		if err != nil {
			return pkg{}, fmt.Errorf("target %s: %w", target.Name, err)
		}
		for _, dependency := range edges {
			if dependency.Package == "" {
				result.dependencies[target.Name] = append(result.dependencies[target.Name], dependency.Name)
			}
		}
	}
	slices.Sort(result.products)
	return result, nil
}

// documented returns the modules the products reach through @_exported
// imports on macOS, excluding the facades themselves. A re-export counts only
// where the importer depends on the module on macOS; any other import sits in
// a branch macOS does not build.
func (sdk pkg) documented() (map[string]bool, error) {
	reached := map[string]bool{}
	pending := slices.Clone(sdk.facades)
	for len(pending) > 0 {
		module := pending[len(pending)-1]
		pending = pending[:len(pending)-1]
		path, ok := sdk.paths[module]
		if !ok {
			continue
		}
		err := filepath.WalkDir(path, func(file string, entry os.DirEntry, err error) error {
			if err != nil || entry.IsDir() || filepath.Ext(file) != ".swift" {
				return err
			}
			data, err := os.ReadFile(file)
			if err != nil {
				return err
			}
			for _, exported := range reexports(string(data)) {
				if _, known := sdk.paths[exported]; known && slices.Contains(sdk.dependencies[module], exported) && !reached[exported] {
					reached[exported] = true
					pending = append(pending, exported)
				}
			}
			return nil
		})
		if err != nil {
			return nil, err
		}
	}
	for _, facade := range sdk.facades {
		delete(reached, facade)
	}
	return reached, nil
}

func reexports(source string) []string {
	var modules []string
	lines := bufio.NewScanner(strings.NewReader(source))
	for lines.Scan() {
		words := strings.Fields(lines.Text())
		if len(words) < 3 || words[0] != "@_exported" {
			continue
		}
		words = words[1:]
		if words[0] == "public" {
			words = words[1:]
		}
		if len(words) >= 2 && words[0] == "import" {
			modules = append(modules, words[1])
		}
	}
	return modules
}

func (sdk pkg) transitive(module string) []string {
	seen := map[string]bool{}
	pending := slices.Clone(sdk.dependencies[module])
	for len(pending) > 0 {
		next := pending[len(pending)-1]
		pending = pending[:len(pending)-1]
		if !seen[next] {
			seen[next] = true
			pending = append(pending, sdk.dependencies[next]...)
		}
	}
	return slices.Sorted(maps.Keys(seen))
}

// conversionOrder places dependencies before dependents, ties broken by name.
func (sdk pkg) conversionOrder(modules map[string]bool) ([]string, error) {
	var order []string
	placed := map[string]bool{}
	for len(order) < len(modules) {
		next := ""
		for _, module := range slices.Sorted(maps.Keys(modules)) {
			if placed[module] {
				continue
			}
			ready := true
			for _, dependency := range sdk.transitive(module) {
				ready = ready && (!modules[dependency] || placed[dependency])
			}
			if ready {
				next = module
				break
			}
		}
		if next == "" {
			return nil, fmt.Errorf("documented modules form a dependency cycle")
		}
		order = append(order, next)
		placed[next] = true
	}
	return order, nil
}

func (sdk pkg) catalog(module string) string {
	entries, err := os.ReadDir(sdk.paths[module])
	if err != nil {
		return ""
	}
	for _, entry := range entries {
		if entry.IsDir() && strings.HasSuffix(entry.Name(), ".docc") {
			return filepath.Join(sdk.paths[module], entry.Name())
		}
	}
	return ""
}

func hostManifest(products []string) string {
	var dependencies []string
	for _, product := range products {
		dependencies = append(dependencies, fmt.Sprintf("                .product(name: %q, package: \"nucleus-sdk\"),", product))
	}
	return `// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "DocsHost",
    platforms: [.macOS("27.0")],
    dependencies: [.package(url: "` + sdkURL + `", from: "0.1.0")],
    targets: [
        .target(
            name: "DocsHost",
            dependencies: [
` + strings.Join(dependencies, "\n") + `
            ],
            swiftSettings: [.interoperabilityMode(.Cxx)])
    ])
`
}
