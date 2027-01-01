// Package windows runs a compile on a Windows host: every command in an
// AppContainer that reads the role's trees and the checkout and writes the
// task's directory, which also holds its home.
package windows

import (
	"context"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/compile"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/winroot"
)

// Installation is the role's trees as a plan names them, each by a place of
// its own.
func Installation(baseline role.Baseline) winroot.Installation {
	return winroot.At(baseline, "@{"+winroot.Swift+"}", "@{"+winroot.Toolset+"}", "@{"+winroot.WindowsSDK+"}")
}

// Run executes plan in directory.
func Run(ctx context.Context, env *task.Env, directory string, plan compile.Plan) (map[string]string, error) {
	installation, err := winroot.Locate(env.Baseline)
	if err != nil {
		return nil, err
	}
	root, variables, err := installation.Action(directory)
	if err != nil {
		return nil, err
	}
	root.Read(env.Workspace)
	return compile.Run(ctx, env, directory, plan, compile.Host{
		Places: map[string]string{
			winroot.Swift: installation.Swift, winroot.Toolset: installation.Toolset, winroot.WindowsSDK: installation.Kit,
		},
		Root: root, Variables: variables,
		Compiler: func(context.Context) ([]byte, error) {
			// The baseline declares the trees by version and digest.
			var identity []byte
			for _, tree := range winroot.Tools {
				declared, err := env.Baseline.Tool(tree)
				if err != nil {
					return nil, err
				}
				identity = append(append(identity, declared...), 0)
			}
			return identity, nil
		},
		ShowModules: func(directory string) string {
			// A container cannot show the cache at another path than the
			// account's.
			root.Write(directory)
			return directory
		},
	})
}
