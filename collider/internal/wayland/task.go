// Package wayland generates the Swift and C sources for the vendored Wayland
// protocols.
package wayland

import (
	"context"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/swiftpkg"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const recipe = identity.Module + "/internal/wayland"

const (
	protocols = "swift-wayland/Protocols"
	core      = protocols + "/wayland/wayland.xml"
)

// The committed roots generation writes.
const (
	serverC        = "swift-wayland/Sources/WaylandServerC"
	clientC        = "swift-wayland/Sources/WaylandClientC"
	protocolsC     = "swift-wayland/protocol-runtime/Sources/WaylandProtocolsC"
	protocolTypes  = "swift-wayland/protocol-runtime/Sources/WaylandProtocolTypes/Generated"
	serverDispatch = "swift-wayland/Sources/WaylandServerDispatch/Generated"
	clientDispatch = "swift-wayland/Sources/WaylandClientDispatch/Generated"
)

// Roots are the committed directories the generated tree covers.
var Roots = []string{serverC, clientC, protocolsC, protocolTypes, serverDispatch, clientDispatch}

// The generator's own sources and the pins of the packages it links.
var generatorSources = []string{
	"Package.swift", "Package.resolved",
	"swift-wayland/Sources/SwiftWaylandGen",
	"swift-wayland/Sources/SwiftWaylandGenerator",
	"swift-wayland/Sources/WaylandProtocolModel",
}

// Protocols Nucleus does not bind: superseded or replaced versions.
var excluded = []string{
	"wayland-protocols/unstable/tablet/tablet-unstable-v2.xml",
	"wayland-protocols/unstable/xdg-shell/xdg-shell-unstable-v5.xml",
	"wayland-protocols/unstable/linux-dmabuf/linux-dmabuf-unstable-v1.xml",
	"protocols/presentation-time.xml",
}

var protocolName = regexp.MustCompile(`<protocol\s+name\s*=\s*"([^"]+)"`)

// Generate builds the generator and writes every generated root. Ubuntu's
// wayland-scanner, beside the libwayland the build links, writes the C
// headers and protocol code.
func Generate(name string) task.Task {
	return task.Task{
		Name:    name,
		Role:    role.Linux,
		Recipe:  recipe,
		Outputs: []string{"tree"},
		Tools:   []string{"swift", "libwayland-bin"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			// SwiftPM resolves the whole root package to build the generator.
			paths := append(append([]string{protocols}, generatorSources...), swiftpkg.LocalPackages...)
			sources, err := identity.GitSources(ctx, env.Workspace, paths)
			return identity.Inputs{Sources: sources}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			if err := swiftpkg.CheckLocalPackages(ctx, env.Workspace); err != nil {
				return nil, err
			}
			records, err := protocolRecords(env.Workspace)
			if err != nil {
				return nil, err
			}
			swift, err := exec.LookPath("swift")
			if err != nil {
				return nil, err
			}
			// SwiftPM's build tree is mutable state of this checkout.
			scratch := filepath.Join(env.Workspace, ".nucleus", "swiftpm", "wayland-generator")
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
			variables := []string{"PATH=" + filepath.Dir(swift) + ":/usr/bin:/bin", "HOME=" + os.Getenv("HOME")}
			command := func(offline bool, path string, args ...string) process.Command {
				return process.Command{Path: path, Args: args, Dir: env.Workspace, Env: variables, Isolated: offline}
			}
			at := func(root string) string { return filepath.Join(stage, root) }
			search := []string{
				"--search-dir", filepath.Join(env.Workspace, protocols, "protocols"),
				"--search-dir", filepath.Join(env.Workspace, protocols, "wayland-protocols"),
			}
			xml := []string{filepath.Join(env.Workspace, core)}
			for _, record := range records {
				xml = append(xml, filepath.Join(env.Workspace, record.path))
			}
			server := append(append([]string{"--mode", "server", "--module", "WaylandServerC"}, search...),
				append([]string{"--types", at(protocolTypes), "--dispatch", at(serverDispatch), at(serverC)}, xml...)...)
			client := append(append([]string{"--mode", "client", "--module", "WaylandClientC"}, search...),
				append([]string{"--dispatch", at(clientDispatch), at(clientC)}, xml...)...)
			err = env.Execute(ctx, []task.Action{
				{Name: name + ".resolve", Command: command(false, swift, "package", "resolve", "--scratch-path", scratch)},
				{
					Name: name + ".generator", After: []string{name + ".resolve"}, Exclusive: true,
					Command: command(true, swift, "build", "--product", "SwiftWaylandGen", "-c", "release",
						"--scratch-path", scratch, "--disable-automatic-resolution"),
				},
				{Name: name + ".server", After: []string{name + ".generator"}, Command: command(true, generator, server...)},
				{
					Name: name + ".scanner", After: []string{name + ".server"},
					Func: func(ctx context.Context, log io.Writer) error {
						for _, record := range records {
							input := filepath.Join(env.Workspace, record.path)
							for _, output := range [][2]string{
								{"server-header", filepath.Join(at(serverC), record.name+"-server-protocol.h")},
								{"client-header", filepath.Join(at(clientC), record.name+"-client-protocol.h")},
								{"public-code", filepath.Join(at(protocolsC), record.name+"-protocol.c")},
							} {
								scan := process.Isolated(ctx, "wayland-scanner", output[0], input, output[1])
								scan.Stdout, scan.Stderr = log, log
								if err := scan.Run(); err != nil {
									return fmt.Errorf("wayland-scanner %s %s: %w", output[0], record.path, err)
								}
							}
						}
						return nil
					},
				},
				{Name: name + ".client", After: []string{name + ".scanner"}, Command: command(true, generator, client...)},
			})
			if err != nil {
				return nil, err
			}
			// The generator records each mode's protocols for its own use.
			for _, root := range []string{serverC, clientC} {
				if err := os.Remove(filepath.Join(stage, root, "generated-protocols.tsv")); err != nil && !os.IsNotExist(err) {
					return nil, err
				}
			}
			tree := filepath.Join(directory, "tree")
			return map[string]string{"tree": tree}, archive.Write(stage, tree)
		},
	}
}

type record struct{ name, path string }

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
