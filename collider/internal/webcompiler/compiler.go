// Package webcompiler stages one read-only host compiler for the browser
// graph. Emscripten keeps a private writable sysroot per link.
package webcompiler

import (
	"context"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/linuxroot"
	"github.com/nucleus-os/nucleus/collider/internal/process"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
	"github.com/nucleus-os/nucleus/collider/internal/websdk"
)

const Name = "web.compiler"
const Mount = "/work/" + websdk.Compiler

func Task() task.Task {
	return linuxroot.Base.Reads(task.Task{Name: Name, Role: role.Linux, Target: "linux-x86_64", Configuration: "release",
		Recipe: identity.Module + "/internal/webcompiler", Outputs: []string{"tree"},
		Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
			return identity.Inputs{Arguments: []string{websdk.Swift.SHA256}}, nil
		}, Run: build})
}

func build(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
	file, release, err := websdk.Swift.Open(ctx, env.Workspace)
	if err != nil {
		return nil, err
	}
	defer release()
	root, err := linuxroot.Base.Root(ctx, env)
	if err != nil {
		return nil, err
	}
	root.Read(file).Write(dir)
	prefix := websdk.Compiler + "/usr/"
	args := []string{"-xf", file, "--exclude=" + prefix + "lib/swift/embedded"}
	for _, path := range strings.Fields("bin/swift-driver bin/swiftc bin/swift-frontend bin/swift-autolink-extract bin/swift-plugin-server bin/clang bin/clang-23 lib/clang lib/swift") {
		args = append(args, prefix+path)
	}
	extract := process.Command{Path: "/usr/bin/tar", Args: args, Dir: dir, Env: []string{"PATH=/usr/bin"}, Isolated: true, Root: root}
	if err := env.Execute(ctx, []task.Action{{Name: Name + ".extract", Class: task.Acquire, Command: extract}}); err != nil {
		return nil, err
	}
	out := dir + "/compiler.tar"
	return map[string]string{"tree": out}, archive.Write(dir+"/"+websdk.Compiler, out)
}
