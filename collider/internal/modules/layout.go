package modules

import (
	"cmp"
	"fmt"
	"path"
	"slices"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/framework"
)

// Owner is a directory that holds first-party modules, and the modules
// declared there. Where a module lives says who owns a change to it and
// nothing more: a directory places a module and grants no dependency
// access, which the module's domain alone decides.
type Owner struct {
	// Root is the directory, relative to the checkout.
	Root string
	// OwnLayout marks a directory whose arrangement its consumer sets: a
	// binding beside its generator and protocol inputs, or a client laid
	// out as an outside consumer of the SDK writes one. Only Root places
	// its modules.
	OwnLayout bool
	Modules   []framework.Module
}

// category is a directory of an owner that holds modules, each in a
// directory of its own name.
type category struct {
	directory string
	// holds reports whether a module of this kind belongs here, and what
	// names the kinds that do.
	holds func(framework.Module) bool
	what  string
}

func isValidation(m framework.Module) bool { return m.Domain == validation }

func isLibrary(m framework.Module) bool {
	return m.Kind == framework.Library || m.Kind == framework.CLibrary || m.Kind == framework.SystemLibrary
}

var categories = []category{
	{"Sources", func(m framework.Module) bool { return m.Kind != framework.TestSuite }, "everything but test suites"},
	{"Tests", func(m framework.Module) bool { return m.Kind == framework.TestSuite }, "test suites"},
	{"Tests/Support", func(m framework.Module) bool { return isValidation(m) && isLibrary(m) }, "the libraries tests share"},
	{"Tests/Fixtures", func(m framework.Module) bool { return isValidation(m) && m.Kind == framework.Executable }, "the programs a test starts"},
	{"Benchmarks", func(m framework.Module) bool { return isValidation(m) && m.Kind != framework.TestSuite }, "benchmarks and their support"},
	{"SanitizerHarnesses", func(m framework.Module) bool { return isValidation(m) && m.Kind == framework.Executable }, "sanitizer harness programs"},
}

// within reports whether name is directory or lies under it.
func within(name, directory string) bool {
	return name == directory || strings.HasPrefix(name, directory+"/")
}

// Place checks where the declarations put each first-party module: under
// the owner that declares it, in the category of what it is, in a directory
// of its own name, reading no file another module reads. It reads the
// declarations alone.
func Place(owners []Owner) error {
	roots := map[string]bool{}
	for _, owner := range owners {
		if owner.Root == "" || path.Clean(owner.Root) != owner.Root || roots[owner.Root] {
			return fmt.Errorf("owner %q: each owner names one clean directory once", owner.Root)
		}
		roots[owner.Root] = true
	}
	var placed []framework.Module
	for _, owner := range owners {
		for _, m := range owner.Modules {
			if m.Package != "" {
				return fmt.Errorf("%s: package %s holds it, so no owner declares it", m.Name, m.Package)
			}
			if !strings.HasPrefix(m.Path, owner.Root+"/") {
				return fmt.Errorf("%s (%s): declared with %s, which holds none of it", m.Name, m.Path, owner.Root)
			}
			for _, other := range owners {
				if len(other.Root) > len(owner.Root) && within(m.Path, other.Root) {
					return fmt.Errorf("%s (%s): declared with %s, but %s owns its directory", m.Name, m.Path, owner.Root, other.Root)
				}
			}
			if !owner.OwnLayout {
				if err := categorized(owner, m); err != nil {
					return err
				}
			}
			placed = append(placed, m)
		}
	}
	for i, m := range placed {
		for _, other := range placed[i+1:] {
			for _, pair := range [][2]framework.Module{{m, other}, {other, m}} {
				if outer, inner := pair[0], pair[1]; within(inner.Path, outer.Path) && !excludes(outer, inner.Path) {
					return fmt.Errorf("%s (%s) and %s (%s) read the same sources", outer.Name, outer.Path, inner.Name, inner.Path)
				}
			}
		}
	}
	return nil
}

// categorized checks m's directory beneath its owner: any subgroups, then
// a category that holds its kind, then its own name.
func categorized(owner Owner, m framework.Module) error {
	parent, leaf := path.Split(strings.TrimPrefix(m.Path, owner.Root+"/"))
	parent = strings.TrimSuffix(parent, "/")
	var names []string
	for _, c := range categories {
		names = append(names, c.directory)
		if parent != c.directory && !strings.HasSuffix(parent, "/"+c.directory) {
			continue
		}
		switch {
		case !c.holds(m):
			return fmt.Errorf("%s (%s): %s holds %s", m.Name, m.Path, c.directory, c.what)
		case leaf != m.Name:
			return fmt.Errorf("%s (%s): a module's directory carries its name", m.Name, m.Path)
		}
		return nil
	}
	return fmt.Errorf("%s (%s): a module of %s lives in a directory of its name under one of %s", m.Name, m.Path, owner.Root, strings.Join(names, ", "))
}

// excludes reports whether outer leaves directory out of its sources on
// every platform.
func excludes(outer framework.Module, directory string) bool {
	for _, platform := range []framework.Platform{framework.Linux, framework.MacOS, framework.Android} {
		if !slices.ContainsFunc(outer.Exclude, func(setting framework.Setting) bool {
			return (len(setting.Platforms) == 0 || slices.Contains(setting.Platforms, platform)) &&
				slices.ContainsFunc(setting.Values, func(excluded string) bool { return within(directory, path.Join(outer.Path, excluded)) })
		}) {
			return false
		}
	}
	return true
}

// sourceExtensions are the files a module compiles or publishes.
var sourceExtensions = []string{".swift", ".c", ".cc", ".cpp", ".m", ".mm", ".h", ".hpp", ".modulemap"}

// Account checks the declarations against files, the checkout's paths a
// build reads: each module's sources, native inputs and exclusions exist,
// every source in a category directory belongs to a module, and no two
// paths differ only by case.
func Account(owners []Owner, files []string) error {
	spellings := map[string]string{}
	for _, file := range files {
		for end := 0; end < len(file); {
			if next := strings.IndexByte(file[end+1:], '/'); next >= 0 {
				end += 1 + next
			} else {
				end = len(file)
			}
			spelled := file[:end]
			if prior, seen := spellings[strings.ToLower(spelled)]; seen && prior != spelled {
				return fmt.Errorf("%s and %s differ only by case", min(prior, spelled), max(prior, spelled))
			}
			spellings[strings.ToLower(spelled)] = spelled
		}
	}
	// A path is a file or a submodule; every prefix of one is a directory.
	exists := func(name string) bool { return spellings[strings.ToLower(name)] == name }
	holds := func(directory string) bool {
		return slices.ContainsFunc(files, func(file string) bool { return strings.HasPrefix(file, directory+"/") })
	}
	var placed []framework.Module
	for _, owner := range owners {
		for _, m := range owner.Modules {
			placed = append(placed, m)
			if !holds(m.Path) {
				return fmt.Errorf("%s (%s): the checkout holds no file there", m.Name, m.Path)
			}
			for _, setting := range m.Exclude {
				for _, excluded := range setting.Values {
					if !exists(path.Join(m.Path, excluded)) {
						return fmt.Errorf("%s (%s): excludes %s, which the checkout does not hold", m.Name, m.Path, excluded)
					}
				}
			}
			for _, resources := range m.Resources {
				if !holds(path.Join(m.Path, resources)) {
					return fmt.Errorf("%s (%s): no resources in %s", m.Name, m.Path, resources)
				}
			}
			switch m.Kind {
			case framework.SystemLibrary:
				if !exists(path.Join(m.Path, "module.modulemap")) {
					return fmt.Errorf("%s (%s): a system library has a module.modulemap at its root", m.Name, m.Path)
				}
			case framework.CLibrary:
				if headers := path.Join(m.Path, cmp.Or(m.PublicHeaders, "include")); !holds(headers) {
					return fmt.Errorf("%s (%s): no public headers in %s", m.Name, m.Path, headers)
				}
			}
			if m.Checkout.Submodule != "" && !exists(m.Checkout.Submodule) {
				return fmt.Errorf("%s (%s): the checkout pins no submodule at %s", m.Name, m.Path, m.Checkout.Submodule)
			}
		}
	}
	var packages []string
	for _, file := range files {
		if path.Base(file) == "Package.swift" {
			packages = append(packages, path.Dir(file))
		}
	}
	for _, file := range files {
		if !slices.Contains(sourceExtensions, path.Ext(file)) {
			continue
		}
		// The most specific owner above a file arranges it.
		var owner *Owner
		for i := range owners {
			if within(file, owners[i].Root) && (owner == nil || len(owners[i].Root) > len(owner.Root)) {
				owner = &owners[i]
			}
		}
		if owner == nil || owner.OwnLayout || !categoryHolds(file[len(owner.Root):]) {
			continue
		}
		inside := func(directory string) bool { return within(file, directory) }
		if slices.ContainsFunc(packages, inside) || slices.ContainsFunc(placed, func(m framework.Module) bool { return inside(m.Path) }) {
			continue
		}
		return fmt.Errorf("%s: no declared module holds it", file)
	}
	return nil
}

// categoryHolds reports whether a path beneath an owner passes through a
// category directory.
func categoryHolds(beneath string) bool {
	return slices.ContainsFunc(categories, func(c category) bool { return strings.Contains(beneath, "/"+c.directory+"/") })
}
