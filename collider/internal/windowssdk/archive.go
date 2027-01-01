package windowssdk

import (
	"context"
	"fmt"
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdk"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/skia"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/winroot"
)

// The same librarian runs on both builders. Keep member paths relative
// to the staging directory so no checkout path enters the archive.
func assemble(ctx context.Context, env *task.Env, build framework.Build, name string, objects []string, directory, link string) error {
	cmd := process.Command{Dir: directory, Isolated: true}
	if build.Role == role.Windows {
		installation, err := winroot.Locate(env.Baseline)
		if err != nil {
			return err
		}
		cmd.Root, cmd.Env, err = installation.Action(directory)
		if err != nil {
			return err
		}
		cmd.Path = installation.Tool("lld-link")
	} else {
		root, err := linuxroot.Compile.Root(ctx, env)
		if err != nil {
			return err
		}
		cmd.Root = root.Write(directory)
		cmd.Env = linuxroot.SwiftVariables()
		cmd.Path = linuxroot.SwiftBin + "/lld-link"
	}
	extract := func(producer, slot, dest string) error {
		tree, err := env.Fetch(ctx, producer, slot)
		if err != nil {
			return err
		}
		return archive.Extract(tree, filepath.Join(directory, dest))
	}
	if err := extract(build.Skia, "tree", "skia"); err != nil {
		return err
	}
	for _, file := range skia.Windows.Runtime {
		if err := sdk.CopyFile(filepath.Join(directory, "skia", "bin", file), filepath.Join(link, file)); err != nil {
			return err
		}
	}
	args := []string{"/lib", "/machine:x64", "/out:" + filepath.Join(link, library+".lib")}
	var loader []string
	for i, producer := range objects {
		dir := fmt.Sprintf("m%d", i)
		if err := extract(producer, "objects", dir); err != nil {
			return err
		}
		entries, err := os.ReadDir(filepath.Join(directory, dir))
		if err != nil {
			return err
		}
		for _, entry := range entries {
			if filepath.Ext(entry.Name()) == ".o" {
				object := filepath.Join(dir, entry.Name())
				if producer == build.CompileTask("WindowsGraphicsLoader") {
					loader = append(loader, object)
				} else {
					args = append(args, object)
				}
			}
		}
	}
	for _, lib := range skia.Windows.Archives {
		args = append(args, filepath.Join("skia", "lib", lib))
	}
	cmd.Args = args
	if len(loader) == 0 {
		return fmt.Errorf("Windows SDK is missing its graphics loader")
	}
	graphics := cmd
	graphics.Args = append([]string{"/lib", "/machine:x64", "/out:" + filepath.Join(link, "vulkan.lib")}, loader...)
	return env.Execute(ctx, []task.Action{
		{Name: name + ".library", Class: task.Link, Command: cmd},
		{Name: name + ".loader", Class: task.Link, Command: graphics},
	})
}
