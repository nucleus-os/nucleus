package windowssdk

import (
	"context"
	"os"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/sdk"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/wincross"
)

// CrossConsumer compiles the external application's source in isolation.
// The only Nucleus inputs on its search paths come from the packaged slice.
func CrossConsumer(name, slice string) task.Task {
	const source = "integration-tests/sdk-consumer/Sources/WindowsConsumer/WindowsConsumer.swift"
	return linuxroot.Compile.Reads(task.Task{
		Name: name, Role: role.Linux, Needs: []string{slice},
		Recipe: identity.Module + "/internal/windowssdk", Outputs: []string{"tree"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			pkg, err := env.Digest(slice, "package")
			if err != nil {
				return identity.Inputs{}, err
			}
			tools, err := wincross.Digest(env.Workspace)
			if err != nil {
				return identity.Inputs{}, err
			}
			sources, err := identity.GitSources(ctx, env.Workspace, []string{source})
			return identity.Inputs{Sources: sources, Consumed: map[string]string{"package": pkg}, Tools: map[string]string{"windows-sdk": tools}}, err
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			pkg, err := env.Fetch(ctx, slice, "package")
			if err != nil {
				return nil, err
			}
			if err := archive.Extract(pkg, filepath.Join(directory, "sdk")); err != nil {
				return nil, err
			}
			if err := sdk.CopyFile(filepath.Join(env.Workspace, source), filepath.Join(directory, "Consumer.swift")); err != nil {
				return nil, err
			}
			root, err := linuxroot.Compile.Root(ctx, env)
			if err != nil {
				return nil, err
			}
			root.Write(directory)
			root.Binds = append(root.Binds, wincross.Bind(env.Workspace))
			layout := wincross.Layout()
			variables := append(linuxroot.SwiftVariables(), "INCLUDE="+strings.Join(layout.Headers(), ";"), "LIB="+strings.Join(layout.Libraries(), ";"))
			bin := filepath.Join(directory, "tree", "bin")
			if err := os.MkdirAll(bin, 0755); err != nil {
				return nil, err
			}
			contents := filepath.Join("sdk", sdk.Windows.Bundle, "windows-x86_64")
			link := filepath.Join(contents, "link")
			if err := sdk.CopyFile(filepath.Join(directory, link, "icudtl.dat"), filepath.Join(bin, "icudtl.dat")); err != nil {
				return nil, err
			}
			// Match SwiftPM's application link order. Import libraries before
			// the archive can expose duplicate symbols hidden by the reverse.
			args := append(layout.SwiftFlags(), "-swift-version", "6",
				"-parse-as-library", "-I", contents, "-L", link)
			for _, lib := range systemLibraries {
				args = append(args, "-l"+lib)
			}
			args = append(args, "-l"+library, "-module-cache-path", "modules", "Consumer.swift", "-o", "tree/bin/WindowsConsumer.exe")
			cmd := process.Command{Path: linuxroot.SwiftBin + "/swiftc", Args: args, Env: variables, Root: root, Dir: directory, Isolated: true}
			if err := env.Execute(ctx, []task.Action{{Name: name + ".compile", Class: task.Link, Command: cmd}}); err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "tree.tar")
			return map[string]string{"tree": output}, archive.Write(filepath.Join(directory, "tree"), output)
		},
	})
}
