// Package wayland generates the Swift and C sources for the vendored Wayland
// protocols.
package wayland

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	selection "github.com/nucleus-os/nucleus/collider/internal/notices/protocols"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/wayland"

const (
	protocols = "bindings/wayland/Protocols"
	core      = protocols + "/wayland/wayland.xml"
)

// The committed roots generation writes.
const (
	wireVectors    = "bindings/wayland/Tests/WaylandWireTests/Generated"
	clientC        = "bindings/wayland/Sources/WaylandClientC"
	protocolsC     = "bindings/wayland/protocol-runtime/Sources/WaylandProtocolsC"
	protocolTypes  = "bindings/wayland/protocol-runtime/Sources/WaylandProtocolTypes/Generated"
	serverDispatch = "bindings/wayland/Sources/WaylandServerDispatch/Generated"
	clientDispatch = "bindings/wayland/Sources/WaylandClientDispatch/Generated"
)

// Roots are the committed directories the generated tree covers.
var Roots = []string{clientC, protocolsC, protocolTypes, serverDispatch, clientDispatch, wireVectors}

// Generator is the generator's own package: its manifest, pins, sources,
// and tests.
const Generator = "bindings/wayland/generator"

// Protocols Nucleus does not bind: superseded or replaced versions.
var excluded = []string{
	"wayland-protocols/unstable/tablet/tablet-unstable-v2.xml",
	"wayland-protocols/unstable/xdg-shell/xdg-shell-unstable-v5.xml",
	"wayland-protocols/unstable/linux-dmabuf/linux-dmabuf-unstable-v1.xml",
}

var protocolName = regexp.MustCompile(`<protocol\s+name\s*=\s*"([^"]+)"`)

// Generate uses the scanner built from the same pinned release as the
// current-client lane. The distribution headers remain the client ABI floor.
func Generate(name, current string) task.Task {
	return linuxroot.Compile.Reads(task.Task{
		Name:    name,
		Role:    role.Linux,
		Recipe:  recipe,
		Outputs: []string{"tree"},
		Needs:   []string{current},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{protocols, Generator, selection.InventoryPath})
			if err != nil {
				return identity.Inputs{}, err
			}
			digest, err := env.Digest(current, "scanner")
			return identity.Inputs{Sources: sources, Consumed: map[string]string{"scanner": digest}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			product, err := env.Fetch(ctx, current, "scanner")
			if err != nil {
				return nil, err
			}
			// The store holds immutable bytes. Set execute permission on a private copy.
			binary, err := os.ReadFile(product)
			if err != nil {
				return nil, err
			}
			scanner := filepath.Join(directory, "wayland-scanner")
			if err := os.WriteFile(scanner, binary, 0755); err != nil {
				return nil, err
			}
			records, err := protocolRecords(env.Workspace)
			if err != nil {
				return nil, err
			}
			// SwiftPM's build tree is mutable state of this checkout.
			scratch, err := generatorScratch(env.Workspace)
			if err != nil {
				return nil, err
			}
			generator := filepath.Join(scratch, "release", "SwiftWaylandGen")
			stage := filepath.Join(directory, "stage")
			for _, root := range Roots {
				if err := os.MkdirAll(filepath.Join(stage, root), 0755); err != nil {
					return nil, err
				}
			}
			if err := os.MkdirAll(filepath.Join(stage, protocolsC, "include"), 0755); err != nil {
				return nil, err
			}
			if err := os.WriteFile(filepath.Join(stage, protocolsC, "include", ".gitkeep"), nil, 0644); err != nil {
				return nil, err
			}
			// The generated sources name no path, so the checkout is read
			// where it is. The scanner and the generator run in the root
			// that built them.
			offline, err := linuxroot.Compile.Root(ctx, env)
			if err != nil {
				return nil, err
			}
			offline.Read(env.Workspace).Write(scratch, directory)
			command := func(root *process.Root, path string, args ...string) process.Command {
				return process.Command{Path: path, Args: args, Dir: env.Workspace, Env: swiftVariables, Isolated: true, Root: root}
			}
			at := func(root string) string { return filepath.Join(stage, root) }
			allowed, err := selection.Load(env.Workspace)
			if err != nil {
				return nil, err
			}
			if !allowed["wayland/wayland.xml"] {
				return nil, fmt.Errorf("core Wayland protocol must be client-compatible")
			}
			xml := []string{filepath.Join(env.Workspace, core)}
			clientXML := slices.Clone(xml)
			var clientRecords []record
			server := []string{"--mode", "server", "--types", at(protocolTypes)}
			for _, record := range records {
				path := filepath.Join(env.Workspace, record.path)
				xml = append(xml, path)
				ok, reviewed := allowed[strings.TrimPrefix(record.path, protocols+"/")]
				if !reviewed {
					return nil, fmt.Errorf("unreviewed protocol %s", record.path)
				}
				if ok {
					clientXML = append(clientXML, path)
					clientRecords = append(clientRecords, record)
				} else {
					server = append(server, "--server-only", record.name)
				}
			}
			if err := writeSignatures(xml, filepath.Join(at(wireVectors), "Signatures.swift")); err != nil {
				return nil, err
			}
			server = append(append(server, at(serverDispatch)), xml...)
			// Resolve references only within the selected client inputs.
			client := append([]string{"--mode", "client", "--module", "WaylandClientC",
				"--dispatch", at(clientDispatch), at(clientC)}, clientXML...)
			err = env.Execute(ctx, []task.Action{
				{Name: name + ".resolve", Class: task.Acquire, Command: command(acquiring(offline), swift, "package", "resolve", "--package-path", Generator,
					"--scratch-path", scratch, "--only-use-versions-from-resolved-file")},
				{
					Name: name + ".generator", After: []string{name + ".resolve"}, Exclusive: true,
					Command: command(offline, swift, "build", "--package-path", Generator, "--product", "SwiftWaylandGen", "-c", "release",
						"--scratch-path", scratch, "--disable-automatic-resolution"),
				},
				{Name: name + ".server", After: []string{name + ".generator"}, Command: command(offline, generator, server...)},
				{
					Name: name + ".scanner", After: []string{name + ".server"},
					Func: func(ctx context.Context, log io.Writer) error {
						for _, record := range clientRecords {
							input := filepath.Join(env.Workspace, record.path)
							for _, output := range [][2]string{
								{"client-header", filepath.Join(at(clientC), record.name+"-client-protocol.h")},
								{"public-code", filepath.Join(at(protocolsC), record.name+"-protocol.c")},
							} {
								scan := command(offline, scanner, output[0], input, output[1]).Exec()
								scan.Stdout, scan.Stderr = log, log
								if err := scan.Run(); err != nil {
									return fmt.Errorf("wayland-scanner %s %s: %w", output[0], record.path, err)
								}
								if output[0] == "public-code" {
									if err := guardLinux(output[1]); err != nil {
										return err
									}
								}
							}
						}
						return nil
					},
				},
				{Name: name + ".client", After: []string{name + ".scanner"}, Command: command(offline, generator, client...)},
			})
			if err != nil {
				return nil, err
			}
			tree := filepath.Join(directory, "tree")
			return map[string]string{"tree": tree}, archive.Write(stage, tree)
		},
	})
}

// swift is the toolchain tree's driver, and swiftVariables what the
// generator's commands run with in a root.
const swift = linuxroot.SwiftBin + "/swift"

var swiftVariables = []string{"PATH=" + linuxroot.SwiftBin + ":/usr/bin", "HOME=" + process.Home}

// generatorScratch is SwiftPM's build tree for the generator's package,
// which the generation and the package's tests share.
func generatorScratch(workspace string) (string, error) {
	scratch := filepath.Join(workspace, ".nucleus", "swiftpm", "wayland-generator")
	return scratch, os.MkdirAll(scratch, 0755)
}

// acquiring is root with the network: SwiftPM fetches the revisions the
// package's resolved file pins, by the tree's own Swift and Git.
func acquiring(root *process.Root) *process.Root {
	online := *root
	online.Network = true
	return &online
}

type record struct{ name, path string }

// guardLinux makes a scanner-written protocol source compile to nothing off
// Linux: WaylandProtocolsC is a Linux-only target that a build for another
// platform may still plan, and its sources include libwayland's headers.
func guardLinux(path string) error {
	source, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	// Clang defines __linux__ for Android too, which must not compile it.
	guarded := "#if defined(__linux__) && !defined(__ANDROID__)  // A Linux-only target compiles to nothing elsewhere.\n" +
		string(source) + "#endif  // defined(__linux__) && !defined(__ANDROID__)\n"
	return os.WriteFile(path, []byte(guarded), 0644)
}

// protocolRecords lists the bound protocols in path order.
func protocolRecords(workspace string) ([]record, error) {
	var records []record
	root := filepath.Join(workspace, protocols)
	err := filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
		if err != nil || entry.IsDir() || filepath.Ext(path) != ".xml" || filepath.Base(path) == "wayland.xml" {
			return err
		}
		relative, err := filepath.Rel(workspace, path)
		if err != nil {
			return err
		}
		relative = filepath.ToSlash(relative)
		if slices.ContainsFunc(excluded, func(suffix string) bool { return strings.HasSuffix(relative, suffix) }) {
			return nil
		}
		data, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		if match := protocolName.FindSubmatch(data); match != nil {
			records = append(records, record{name: string(match[1]), path: relative})
		}
		return nil
	})
	slices.SortFunc(records, func(left, right record) int { return strings.Compare(left.path, right.path) })
	return records, err
}

// GeneratorTests runs the generator package's tests on the toolchain that
// generates with it.
func GeneratorTests(name string) task.Task {
	return linuxroot.Compile.Reads(task.Task{
		Name:    name,
		Role:    role.Linux,
		Recipe:  recipe,
		Outputs: []string{"record"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{Generator})
			if err == nil {
				var selection []byte
				if selection, err = json.Marshal(env.Test); err == nil {
					return identity.Inputs{Arguments: []string{string(selection)}, Sources: sources}, nil
				}
			}
			return identity.Inputs{}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			variables := slices.Clone(swiftVariables)
			if env.Test.Seed != 0 {
				variables = append(variables, fmt.Sprintf("NUCLEUS_TEST_SEED=0x%x", env.Test.Seed))
			}
			scratch, err := generatorScratch(env.Workspace)
			if err != nil {
				return nil, err
			}
			offline, err := linuxroot.Compile.Root(ctx, env)
			if err != nil {
				return nil, err
			}
			offline.Read(env.Workspace).Write(scratch)
			common := []string{"--package-path", Generator, "--scratch-path", scratch}
			test := append(append([]string{"test"}, common...), "--disable-automatic-resolution")
			for _, filter := range env.Test.Filters {
				test = append(test, "--filter", filter)
			}
			for _, skip := range env.Test.Skips {
				test = append(test, "--skip", skip)
			}
			if env.Test.Repetitions > 1 {
				test = append(test, "--maximum-repetitions", strconv.Itoa(env.Test.Repetitions),
					"--repeat-until", "fail")
			}
			if err := env.Execute(ctx, []task.Action{
				{Name: name + ".resolve", Class: task.Acquire, Command: process.Command{
					Path: swift, Dir: env.Workspace, Env: variables, Isolated: true, Root: acquiring(offline),
					Args: append(append([]string{"package", "resolve"}, common...), "--only-use-versions-from-resolved-file")}},
				{Name: name + ".test", After: []string{name + ".resolve"}, Class: task.Test, Exclusive: true,
					Command: process.Command{Path: swift, Dir: env.Workspace, Env: variables, Args: test, Isolated: true, Root: offline}},
			}); err != nil {
				return nil, err
			}
			record := filepath.Join(directory, "record.json")
			data, err := json.Marshal(env.Test)
			if err != nil {
				return nil, err
			}
			return map[string]string{"record": record}, os.WriteFile(record, data, 0644)
		},
	})
}
