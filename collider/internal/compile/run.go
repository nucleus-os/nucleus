package compile

import (
	"context"
	"fmt"
	"io"
	"io/fs"
	"maps"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Host is what the machine of a role gives a compile.
type Host struct {
	// Places are the paths of the role's own places.
	Places map[string]string
	// Root is what the commands see of the host, and Variables follow the
	// plan's in their environment.
	Root      *process.Root
	Variables []string
	// Compiler identifies the compiler and every header it reads, which a
	// module cache belongs to.
	Compiler func(ctx context.Context) ([]byte, error)
	// ShowModules has the root show the module cache at directory, and
	// returns where the commands find it.
	ShowModules func(directory string) string
	// PackageFlags are the compiler flags pkg-config has for a system
	// library, on a role that reads any so.
	PackageFlags func(run func(path string, args ...string) process.Command, name string) ([]string, error)
}

// Inputs are what a plan reads, staged on a host.
type Inputs struct {
	plan      Plan
	host      Host
	workspace string
	directory string
	places    map[string]string
	variables []string
	lists     map[string][]string
	// root is the directory of the sources, and each is named, from the
	// checkout.
	root    string
	sources []string
}

// Stage extracts and writes what plan's commands read under directory.
func Stage(ctx context.Context, env *task.Env, directory string, plan Plan, host Host) (*Inputs, error) {
	out, err := filepath.Rel(env.Workspace, directory)
	if err != nil {
		return nil, err
	}
	in := &Inputs{
		plan: plan, host: host, workspace: env.Workspace, directory: directory,
		places: map[string]string{"checkout": env.Workspace, "task": directory, "out": out},
		lists:  map[string][]string{},
	}
	maps.Copy(in.places, host.Places)
	for _, producer := range plan.Trees {
		if in.places["tree:"+producer], err = env.Tree(ctx, producer); err != nil {
			return nil, err
		}
	}
	for _, imported := range plan.Imports {
		held, err := env.Fetch(ctx, imported.Producer, imported.Slot)
		if err != nil {
			return nil, err
		}
		destination := filepath.Join(directory, staged, imported.Producer)
		if err := os.MkdirAll(filepath.Dir(destination), 0755); err != nil {
			return nil, err
		}
		if err := archive.Extract(held, destination); err != nil {
			return nil, err
		}
	}
	for _, name := range plan.Directories {
		if err := os.Mkdir(filepath.Join(directory, filepath.FromSlash(name)), 0755); err != nil {
			return nil, err
		}
	}
	for _, file := range plan.Files {
		if err := os.WriteFile(filepath.Join(directory, filepath.FromSlash(file.Path)), []byte(file.Contents), 0644); err != nil {
			return nil, err
		}
	}
	for _, fetched := range plan.Fetched {
		// The root shows the task's directory and not the store.
		held, err := env.Fetch(ctx, fetched.Producer, fetched.Slot)
		if err != nil {
			return nil, err
		}
		data, err := os.ReadFile(held)
		if err != nil {
			return nil, err
		}
		if err := os.WriteFile(filepath.Join(directory, filepath.FromSlash(fetched.Path)), data, 0644); err != nil {
			return nil, err
		}
	}
	if plan.Headers != nil {
		include, err := in.expand(plan.Headers.Directory)
		if err != nil {
			return nil, err
		}
		if err := publishHeaders(plan.Headers.Module, include, filepath.Join(directory, plan.Headers.To)); err != nil {
			return nil, err
		}
	}
	for _, variable := range plan.Variables {
		if variable, err = in.expand(variable); err != nil {
			return nil, err
		}
		in.variables = append(in.variables, variable)
	}
	in.variables = append(in.variables, host.Variables...)
	if in.sources, err = in.findSources(); err != nil {
		return nil, err
	}
	for name, expansion := range plan.Lists {
		if in.lists[name], err = in.list(expansion); err != nil {
			return nil, err
		}
	}
	return in, nil
}

// expand puts the host's paths in place of the places value names.
func (in *Inputs) expand(value string) (string, error) {
	var unknown error
	expanded := place.ReplaceAllStringFunc(value, func(match string) string {
		end := strings.IndexByte(match, '}')
		found, known := in.places[match[2:end]]
		if !known {
			unknown = fmt.Errorf("%s: the host has no place %s", in.plan.Task, match[:end+1])
		}
		return found + filepath.FromSlash(match[end+1:])
	})
	return expanded, unknown
}

// Arguments are args as the host's compiler takes them.
func (in *Inputs) Arguments(args []string) ([]string, error) {
	var expanded []string
	for _, arg := range args {
		name, isList := strings.CutPrefix(arg, "@[")
		if !isList {
			arg, err := in.expand(arg)
			if err != nil {
				return nil, err
			}
			expanded = append(expanded, arg)
			continue
		}
		name = strings.TrimSuffix(name, "]")
		listed, known := in.lists[name]
		if span, primary := strings.CutPrefix(name, "sources:"); primary {
			var first, last int
			if _, err := fmt.Sscanf(span, "%d-%d", &first, &last); err != nil || first < 0 || last > len(in.sources) || first >= last {
				return nil, fmt.Errorf("%s: %s names no sources", in.plan.Task, arg)
			}
			for i, source := range in.sources {
				if first <= i && i < last {
					expanded = append(expanded, "-primary-file")
				}
				expanded = append(expanded, source)
			}
			continue
		}
		if name == "sources" {
			listed, known = in.sources, true
		}
		if !known {
			return nil, fmt.Errorf("%s: the plan has no list %s", in.plan.Task, arg)
		}
		expanded = append(expanded, listed...)
	}
	return expanded, nil
}

// ClangArguments are args as Arguments gives them, with every path in the
// checkout named from it. A sanitizer's report and the name of an unnamed type
// carry a header's path as the compiler was given it, which no prefix map
// rewrites, so clang is given none that names where the checkout is. The
// spelling is the one the prefix map gives an absolute path.
func (in *Inputs) ClangArguments(args []string) ([]string, error) {
	flags, err := in.Arguments(args)
	for i, flag := range flags {
		if joined, ok := strings.CutPrefix(flag, "-I"); ok && filepath.IsAbs(joined) {
			flags[i] = "-I" + in.fromCheckout(joined)
		} else if filepath.IsAbs(flag) {
			flags[i] = in.fromCheckout(flag)
		}
	}
	return flags, err
}

func (in *Inputs) fromCheckout(path string) string {
	if relative, err := filepath.Rel(in.workspace, path); err == nil && filepath.IsLocal(relative) {
		return "." + string(filepath.Separator) + relative
	}
	return path
}

// Primary stands for the compile's sources with those from first up to last
// marked as the ones the command compiles.
func Primary(first, last int) string { return List(fmt.Sprintf("sources:%d-%d", first, last)) }

// list expands what depends on the inputs.
func (in *Inputs) list(expansion Expansion) ([]string, error) {
	var found []string
	add := func(argument string) {
		if expansion.Prefix != "" {
			found = append(found, expansion.Prefix)
		}
		found = append(found, argument)
	}
	for _, directory := range expansion.Directories {
		directory, err := in.expand(directory)
		if err != nil {
			return nil, err
		}
		if info, err := os.Stat(directory); err == nil && info.IsDir() {
			add(expansion.Option)
			add(directory)
		}
	}
	for _, name := range expansion.Packages {
		if in.host.PackageFlags == nil {
			return nil, fmt.Errorf("%s: the host has no pkg-config to ask about %s", in.plan.Task, name)
		}
		flags, err := in.host.PackageFlags(func(path string, args ...string) process.Command { return in.command(path, "", args) }, name)
		if err != nil {
			return nil, err
		}
		for _, flag := range flags {
			add(flag)
		}
	}
	return found, nil
}

// findSources names each source from the checkout. Swift Testing records the
// spelling of the source argument even with debug prefix maps.
func (in *Inputs) findSources() ([]string, error) {
	if in.plan.Sources.Directory == "" {
		return nil, nil
	}
	absolute, err := in.expand(in.plan.Sources.Directory)
	if err != nil {
		return nil, err
	}
	if in.root, err = filepath.Rel(in.workspace, absolute); err != nil {
		return nil, err
	}
	var found []string
	for _, source := range in.plan.Sources.Paths {
		found = append(found, filepath.Join(in.root, filepath.FromSlash(source)))
	}
	if len(in.plan.Sources.Extensions) > 0 {
		excluded := map[string]bool{}
		for _, exclusion := range in.plan.Sources.Exclude {
			excluded[filepath.Join(absolute, filepath.FromSlash(exclusion))] = true
		}
		if err := filepath.WalkDir(absolute, func(path string, entry fs.DirEntry, err error) error {
			switch {
			case err != nil:
				return err
			case excluded[path] && entry.IsDir():
				return filepath.SkipDir
			case excluded[path] || entry.IsDir() || !slices.Contains(in.plan.Sources.Extensions, filepath.Ext(path)):
				return nil
			}
			source, err := filepath.Rel(in.workspace, path)
			found = append(found, source)
			return err
		}); err != nil {
			return nil, err
		}
	}
	for _, name := range in.plan.Sources.Files {
		found = append(found, filepath.Join(in.places["out"], filepath.FromSlash(name)))
	}
	return found, nil
}

// command is a command of the compile in directory.
func (in *Inputs) command(path, directory string, args []string) process.Command {
	return process.Command{Path: path, Args: args, Dir: directory, Env: in.variables, Isolated: true, Root: in.host.Root}
}

// Run executes plan in directory and returns its outputs. The paths of what it
// reads and writes there are the same for every execution of the task in a
// checkout.
func Run(ctx context.Context, env *task.Env, directory string, plan Plan, host Host) (map[string]string, error) {
	in, err := Stage(ctx, env, directory, plan, host)
	if err != nil {
		return nil, err
	}
	outputs := map[string]string{}
	write := func(early bool) error {
		for _, made := range plan.Archives {
			if made.Early != early {
				continue
			}
			from, err := in.expand(made.Directory)
			if err != nil {
				return err
			}
			output := filepath.Join(directory, made.Slot+".tar")
			if err := archive.Write(from, output); err != nil {
				return err
			}
			outputs[made.Slot] = output
		}
		return nil
	}
	handedOn := false
	handOn := func() error {
		for _, name := range plan.Discarded {
			if err := os.Remove(filepath.Join(directory, filepath.FromSlash(name))); err != nil && !os.IsNotExist(err) {
				return err
			}
		}
		handedOn = true
		if err := write(true); err != nil || !plan.Contract {
			return err
		}
		outputs["contract"] = filepath.Join(directory, "contract")
		return writeContract(outputs["interface"], outputs["contract"])
	}
	if plan.Exposure != nil {
		if outputs["record"], err = in.expose(ctx, env); err != nil {
			return nil, err
		}
	}
	if len(plan.Commands) > 0 {
		if len(in.sources) == 0 {
			return nil, fmt.Errorf("%s has no Swift sources", plan.Task)
		}
		if plan.caches() {
			modules, release, err := moduleCache(ctx, host)
			if err != nil {
				return nil, err
			}
			defer release()
			in.places["modules"] = modules
		}
		actions, err := in.swift()
		if err != nil {
			return nil, err
		}
		if plan.Emits != "" {
			// Clients compile against the module while its object still
			// compiles.
			actions = append(actions, task.Action{
				Name: plan.Task + ".offer", After: []string{plan.Task + "." + plan.Emits}, Class: task.Package,
				Func: func(context.Context, io.Writer) error {
					if err := handOn(); err != nil {
						return err
					}
					return env.Offer(maps.Clone(outputs))
				},
			})
		}
		if err := env.Execute(ctx, actions); err != nil {
			return nil, err
		}
	}
	if plan.Clang != nil {
		actions, err := in.clang()
		if err != nil {
			return nil, err
		}
		if err := env.Execute(ctx, actions); err != nil {
			return nil, err
		}
	}
	if !handedOn {
		if err := handOn(); err != nil {
			return nil, err
		}
	}
	if err := write(false); err != nil {
		return nil, err
	}
	if plan.Evidence {
		if outputs["imports"], err = in.evidence(); err != nil {
			return nil, err
		}
	}
	return outputs, nil
}

// swift are the actions of the plan's Swift commands.
func (in *Inputs) swift() ([]task.Action, error) {
	var actions []task.Action
	for _, command := range in.plan.Commands {
		compiler, err := in.expand(command.Path)
		if err != nil {
			return nil, err
		}
		args, err := in.Arguments(command.Args)
		if err != nil {
			return nil, err
		}
		action := task.Action{Name: in.plan.Task + "." + command.Name, Command: in.command(compiler, in.workspace, args)}
		if command.Name != Scan {
			action.Class = task.Compile
		}
		for _, name := range command.After {
			action.After = append(action.After, in.plan.Task+"."+name)
		}
		actions = append(actions, action)
	}
	return actions, nil
}

// Cxx reports whether clang compiles source as C++.
func Cxx(source string) bool {
	extension := filepath.Ext(source)
	return extension == ".cpp" || extension == ".cc" || extension == ".mm"
}

// headersFile is where in the task's directory clang names the headers that
// source i includes.
func headersFile(i int) string { return fmt.Sprintf("headers-%d.d", i) }

// clang are the actions that compile the plan's C and C++ sources, each into
// its own object among the task's.
func (in *Inputs) clang() ([]task.Action, error) {
	compiler, err := in.expand(in.plan.Clang.Path)
	if err != nil {
		return nil, err
	}
	flags, err := in.ClangArguments(in.plan.Clang.Args)
	if err != nil {
		return nil, err
	}
	var actions []task.Action
	for i, source := range in.sources {
		object := fmt.Sprintf("%03d-%s.o", i, filepath.Base(source))
		args := slices.Clone(flags)
		if Cxx(source) {
			args = append(slices.Clone(in.plan.Clang.Cxx), args...)
		}
		args = append(args, "-c", source, "-o", filepath.Join(in.directory, "objects", object))
		if in.plan.Clang.NamesObject {
			args = append(args, "-Xclang", "-object-file-name="+object)
		}
		if in.plan.Evidence {
			args = append(args, "-MD", "-MF", filepath.Join(in.directory, headersFile(i)))
		}
		name := strings.TrimPrefix(filepath.ToSlash(source), filepath.ToSlash(in.root)+"/")
		actions = append(actions, task.Action{
			Name: in.plan.Task + "." + name, Class: task.Compile, Command: in.command(compiler, in.workspace, args),
		})
	}
	return actions, nil
}

// evidence writes the modules of the plan's imports that the sources name.
// System and toolchain imports stay external.
func (in *Inputs) evidence() (string, error) {
	var names []string
	if len(in.plan.Commands) > 0 {
		data, err := os.ReadFile(filepath.Join(in.directory, ImportsFile))
		if err != nil {
			return "", err
		}
		for _, name := range strings.Fields(string(data)) {
			if slices.ContainsFunc(in.plan.Imports, func(imported Import) bool { return imported.Module == name }) {
				names = append(names, name)
			}
		}
	} else {
		var err error
		if names, err = headerReads(in.directory, len(in.sources), in.plan.Imports); err != nil {
			return "", err
		}
	}
	output := filepath.Join(in.directory, "imports.txt")
	return output, os.WriteFile(output, Evidence(names), 0644)
}

// Evidence is what a compile writes of the modules its sources import.
func Evidence(names []string) []byte {
	return []byte(strings.Join(slices.Compact(slices.Sorted(slices.Values(names))), "\n") + "\n")
}

// headerReads are the imports whose headers the depfiles of count sources
// under directory name. A transitive include through another module's public
// header is not a Swift import. Clang on Windows can write native separators
// in its Make depfiles, optionally escaped, and task names contain neither
// whitespace nor backslashes.
func headerReads(directory string, count int, imports []Import) ([]string, error) {
	var names []string
	for i := range count {
		data, err := os.ReadFile(filepath.Join(directory, headersFile(i)))
		if err != nil {
			return nil, err
		}
		paths := strings.NewReplacer(`\\`, "/", `\`, "/").Replace(string(data))
		for _, imported := range imports {
			if strings.Contains(paths, "/"+staged+"/"+imported.Producer+"/") {
				names = append(names, imported.Module)
			}
		}
	}
	return names, nil
}

// publishHeaders copies the public headers of the C module at root to
// destination with a module.modulemap at its root: its own, or the one
// SwiftPM's conventions would generate.
func publishHeaders(module, root, destination string) error {
	include := filepath.Join(root, "include")
	if _, err := os.Stat(include); err != nil {
		return os.MkdirAll(destination, 0755)
	}
	if err := os.CopyFS(destination, os.DirFS(include)); err != nil {
		return err
	}
	found, err := filepath.Glob(filepath.Join(destination, "*.modulemap"))
	if err != nil {
		return err
	}
	written := filepath.Join(destination, "module.modulemap")
	if len(found) > 0 {
		if found[0] == written {
			return nil
		}
		return os.Rename(found[0], written)
	}
	exists := func(name string) bool {
		_, err := os.Stat(filepath.Join(include, filepath.FromSlash(name)))
		return err == nil
	}
	umbrella := `umbrella "."`
	switch {
	case exists(module + ".h"):
		umbrella = fmt.Sprintf("umbrella header %q", module+".h")
	case exists(path.Join(module, module+".h")):
		umbrella = fmt.Sprintf("umbrella header %q", path.Join(module, module+".h"))
	case exists(module):
		umbrella = fmt.Sprintf("umbrella %q", module)
	}
	contents := fmt.Sprintf("module %s {\n    %s\n    export *\n}\n", module, umbrella)
	return os.WriteFile(written, []byte(contents), 0644)
}
