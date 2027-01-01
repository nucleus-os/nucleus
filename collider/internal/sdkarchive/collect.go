package sdkarchive

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/framework"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdk"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// Producers are the compiles an archive of products holds the objects of,
// and those whose public interfaces ship beside it.
func Producers(build framework.Build, products []string) (objects, interfaces []string) {
	for _, unit := range build.Graph.Closure(products, build.Platform()) {
		module := build.Graph.Module(unit)
		producer := build.CompileTask(unit)
		if module.Kind != framework.SystemLibrary {
			objects = append(objects, producer)
		}
		if module.Public {
			interfaces = append(interfaces, producer)
		}
	}
	return objects, interfaces
}

// Union joins lists of tasks, each once.
func Union(lists ...[]string) []string {
	var names []string
	for _, name := range slices.Concat(lists...) {
		if !slices.Contains(names, name) {
			names = append(names, name)
		}
	}
	return names
}

// WriteMembers writes each object under its name in directory and returns
// the names in order.
func WriteMembers(objects []Object, directory string) ([]string, error) {
	var members []string
	for _, o := range objects {
		if slices.Contains(members, o.Name) {
			return nil, fmt.Errorf("two objects are named %s", o.Name)
		}
		members = append(members, o.Name)
		if err := os.WriteFile(filepath.Join(directory, o.Name), o.Data, 0644); err != nil {
			return nil, err
		}
	}
	return members, nil
}

// PlaceInterface copies a public module's textual interface, the only form
// of a module the SDK carries.
func PlaceInterface(ctx context.Context, env *task.Env, producer, staging, contents string) error {
	tree, err := env.Fetch(ctx, producer, "interface")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(staging), 0755); err != nil {
		return err
	}
	if err := archive.Extract(tree, staging); err != nil {
		return err
	}
	found, err := filepath.Glob(filepath.Join(staging, "*.swiftinterface"))
	if err != nil {
		return err
	}
	placed := false
	for _, path := range found {
		name := filepath.Base(path)
		if strings.HasSuffix(name, ".package.swiftinterface") || strings.HasSuffix(name, ".private.swiftinterface") {
			continue
		}
		if err := sdk.CopyFile(path, filepath.Join(contents, name)); err != nil {
			return err
		}
		placed = true
	}
	if !placed {
		return fmt.Errorf("%s has no public interface", producer)
	}
	return nil
}

// Collect reads, with read, every object of the frameworks and what they
// reach of Skia.
func Collect(ctx context.Context, env *task.Env, producers []string, prebuilt, directory string, read Reader) ([]Object, error) {
	frameworks, err := FrameworkObjects(ctx, env, producers, directory, read)
	if err != nil {
		return nil, err
	}
	tree, err := env.Fetch(ctx, prebuilt, "tree")
	if err != nil {
		return nil, err
	}
	staging := filepath.Join(directory, "skia")
	if err := archive.Extract(tree, staging); err != nil {
		return nil, fmt.Errorf("unpack the Skia prebuilt: %w", err)
	}
	return WithSkia(frameworks, staging, read)
}

func FrameworkObjects(ctx context.Context, env *task.Env, producers []string, directory string, read Reader) ([]Object, error) {
	var frameworks []Object
	for _, producer := range producers {
		tree, err := env.Fetch(ctx, producer, "objects")
		if err != nil {
			return nil, err
		}
		staging := filepath.Join(directory, "objects", producer)
		if err := os.MkdirAll(filepath.Dir(staging), 0755); err != nil {
			return nil, err
		}
		if err := archive.Extract(tree, staging); err != nil {
			return nil, err
		}
		paths, err := filepath.Glob(filepath.Join(staging, "*.o"))
		if err != nil {
			return nil, err
		}
		module := strings.Split(producer, ".")[1]
		for _, path := range paths {
			data, err := os.ReadFile(path)
			if err != nil {
				return nil, err
			}
			o, err := read(module+"-"+filepath.Base(path), data)
			if err != nil {
				return nil, err
			}
			frameworks = append(frameworks, o)
		}
	}
	return frameworks, nil
}

// WithSkia appends only native objects reachable from the framework objects.
func WithSkia(frameworks []Object, staging string, read Reader) ([]Object, error) {
	var skia []Object
	archives, err := filepath.Glob(filepath.Join(staging, "lib", "*.a"))
	if err != nil || len(archives) == 0 {
		return nil, fmt.Errorf("the Skia prebuilt has no static archives")
	}
	for _, path := range archives {
		members, err := ReadArchive(path, read)
		if err != nil {
			return nil, err
		}
		skia = append(skia, members...)
	}
	return append(frameworks, Reachable(frameworks, skia)...), nil
}
