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

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/hostswift"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	selection "github.com/bitmeadowhq/bitmeadow/collider/internal/notices/protocols"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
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

// Protocols Bitmeadow does not bind: superseded or replaced versions.
var excluded = []string{
	"wayland-protocols/unstable/tablet/tablet-unstable-v2.xml",
	"wayland-protocols/unstable/xdg-shell/xdg-shell-unstable-v5.xml",
	"wayland-protocols/unstable/linux-dmabuf/linux-dmabuf-unstable-v1.xml",
}

var protocolName = regexp.MustCompile(`<protocol\s+name\s*=\s*"([^"]+)"`)

// Generate uses the scanner of the same pinned release as the current-client
// lane, on whichever host runs it. The distribution headers remain the client
// ABI floor.
func Generate(name string) task.Task {
	return hostswift.Reads(task.Task{
		Name:    name,
		Recipe:  recipe,
		Outputs: []string{"tree"},
		Needs:   []string{syntax},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{protocols, Generator, selection.InventoryPath})
			if err != nil {
				return identity.Inputs{}, err
			}
			digest, err := env.Digest(syntax, "tree")
			return identity.Inputs{Arguments: []string{currentVersion, currentSHA256}, Sources: sources,
				Consumed: map[string]string{"swift-syntax": digest}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			records, err := protocolRecords(env.Workspace)
			if err != nil {
				return nil, err
			}
			staged, err := stageGenerator(ctx, env)
			if err != nil {
				return nil, err
			}
			// The generated sources name no path, so the checkout is read
			// where it is.
			toolchain, err := hostswift.Open(ctx, env, directory, staged.root)
			if err != nil {
				return nil, err
			}
			scanner, actions, err := scannerActions(ctx, name, directory, toolchain)
			if err != nil {
				return nil, err
			}
			build, err := staged.swift(toolchain, "build", "--product", "SwiftWaylandGen")
			if err != nil {
				return nil, err
			}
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
			err = env.Execute(ctx, append(actions,
				task.Action{Name: name + ".generator", Exclusive: true, Command: build},
				task.Action{Name: name + ".server", After: []string{name + ".generator"}, Command: toolchain.Run(env.Workspace, staged.program(), server...)},
				task.Action{
					Name: name + ".scanner", After: []string{name + ".server", name + ".scanner-compile"},
					Func: func(ctx context.Context, log io.Writer) error {
						for _, record := range clientRecords {
							input := filepath.Join(env.Workspace, record.path)
							for _, output := range [][2]string{
								{"client-header", filepath.Join(at(clientC), record.name+"-client-protocol.h")},
								{"public-code", filepath.Join(at(protocolsC), record.name+"-protocol.c")},
							} {
								scan := toolchain.Run(env.Workspace, scanner, output[0], input, output[1]).Exec()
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
				task.Action{Name: name + ".client", After: []string{name + ".scanner"}, Command: toolchain.Run(env.Workspace, staged.program(), client...)},
			))
			if err != nil {
				return nil, err
			}
			tree := filepath.Join(directory, "tree")
			return map[string]string{"tree": tree}, archive.Write(stage, tree)
		},
	})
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
		Needs:   []string{syntax},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{Generator})
			if err != nil {
				return identity.Inputs{}, err
			}
			selected, err := json.Marshal(env.Test)
			if err != nil {
				return identity.Inputs{}, err
			}
			digest, err := env.Digest(syntax, "tree")
			return identity.Inputs{Arguments: []string{string(selected)}, Sources: sources,
				Consumed: map[string]string{"swift-syntax": digest}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			staged, err := stageGenerator(ctx, env)
			if err != nil {
				return nil, err
			}
			toolchain, err := hostswift.Open(ctx, env, directory, staged.root)
			if err != nil {
				return nil, err
			}
			var test []string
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
			command, err := staged.swift(toolchain, "test", test...)
			if err != nil {
				return nil, err
			}
			if env.Test.Seed != 0 {
				command.Env = append(slices.Clone(command.Env), fmt.Sprintf("BITMEADOW_TEST_SEED=0x%x", env.Test.Seed))
			}
			if err := env.Execute(ctx, []task.Action{
				{Name: name + ".test", Class: task.Test, Exclusive: true, Command: command},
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
