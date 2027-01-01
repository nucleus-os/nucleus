package webcompiler

import (
	"context"
	"os"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Install leases one immutable Emscripten tree per verified archive.
// Only the staging action can write it. Users mount it at /work/install.
func Install(ctx context.Context, env *task.Env, root *process.Root, name string) (cache.Lease, error) {
	store, err := cache.Open("environments")
	if err != nil {
		return cache.Lease{}, err
	}
	return store.Use(ctx, "emscripten-"+Emscripten.SHA256, func(path string) bool {
		info, err := os.Stat(path + "/emscripten/emcc")
		return err == nil && info.Mode().IsRegular()
	}, func(stage string) error {
		file, release, err := Emscripten.Open(ctx, env.Workspace)
		if err != nil {
			return err
		}
		defer release()
		if err := os.Mkdir(stage, 0700); err != nil {
			return err
		}
		command := process.Command{Path: "/usr/bin/tar", Args: []string{"-xf", "/archive", "--strip-components=1", "install"}, Dir: "/stage", Env: []string{"PATH=/usr/bin"}, Isolated: true,
			Root: root.With(process.Bind{Source: file, Target: "/archive"}, process.Bind{Source: stage, Target: "/stage", Writable: true})}
		return env.Execute(ctx, []task.Action{{Name: name + ".emscripten", Class: task.Acquire, Command: command}})
	})
}
