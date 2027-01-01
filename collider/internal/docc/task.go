// Package docc renders the SDK's API documentation site from the symbols
// each platform's package carries.
package docc

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/release"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdklayout"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/surface"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

// The publisher fills the version into the site's HTML pages, so its
// placeholder must appear nowhere else.
const hostingBasePath = "bitmeadow-sdk/" + sdklayout.VersionPlaceholder

// Site renders the documentation of every module the packages document,
// under one landing page, as a deterministic tar of the static site. DocC
// merges what several platforms declare into one page, which names the
// platforms, so the site is for exactly the platforms it is given. A
// package without symbols adds nothing.
func Site(name string, packages []string) task.Task {
	return linuxroot.Compile.Reads(task.Task{
		Name: name, Role: role.Linux, Needs: packages,
		Recipe: identity.Module + "/internal/docc", Outputs: []string{"site"},
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			consumed := map[string]string{}
			for _, member := range packages {
				digest, err := env.Digest(member, "release")
				if err != nil {
					return identity.Inputs{}, err
				}
				consumed[member] = digest
			}
			return identity.Inputs{Arguments: []string{hostingBasePath}, Consumed: consumed}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			symbols := filepath.Join(directory, "symbols")
			modules := map[string][]string{}
			for _, member := range packages {
				tree, err := env.Fetch(ctx, member, "release")
				if err != nil {
					return nil, err
				}
				unpacked := filepath.Join(directory, member)
				if err := archive.Extract(tree, unpacked); err != nil {
					return nil, err
				}
				if err := collect(filepath.Join(unpacked, release.SymbolsDirectory), symbols, member, modules); err != nil {
					return nil, fmt.Errorf("read the symbols of %s: %w", member, err)
				}
			}
			order, err := conversionOrder(modules)
			if err != nil {
				return nil, err
			}
			root, err := linuxroot.Compile.Root(ctx, env)
			if err != nil {
				return nil, err
			}
			root.Write(directory)
			docc := func(args ...string) process.Command {
				// DocC sorts the keys of the JSON it writes only when it
				// pretty-prints it; otherwise every build orders them
				// differently.
				return process.Command{Path: linuxroot.SwiftBin + "/docc", Args: args, Dir: directory,
					Env: append(linuxroot.SwiftVariables(), "DOCC_JSON_PRETTYPRINT=YES"), Isolated: true, Root: root}
			}
			archives := filepath.Join(directory, "archives")
			if err := os.Mkdir(archives, 0755); err != nil {
				return nil, err
			}
			archived := func(module string) string { return filepath.Join(archives, module+".doccarchive") }
			var actions []task.Action
			for _, module := range order {
				arguments := []string{"convert"}
				if catalog := filepath.Join(symbols, module, module+".docc"); isDirectory(catalog) {
					arguments = append(arguments, catalog)
				}
				arguments = append(arguments,
					"--additional-symbol-graph-dir", filepath.Join(symbols, module, "graphs"),
					"--fallback-display-name", module,
					"--fallback-bundle-identifier", "cloud.bitmeadow."+module,
					"--output-path", archived(module),
					"--enable-experimental-external-link-support")
				step := task.Action{Name: name + ".convert." + module}
				for _, dependency := range transitive(modules, module) {
					arguments = append(arguments, "--dependency", archived(dependency))
					step.After = append(step.After, name+".convert."+dependency)
				}
				step.Command = docc(arguments...)
				actions = append(actions, step)
			}
			merged, site := filepath.Join(directory, "BitmeadowSDK.doccarchive"), filepath.Join(directory, "site")
			merge := []string{"merge"}
			merging := task.Action{Name: name + ".merge"}
			for _, module := range slices.Sorted(maps.Keys(modules)) {
				merge = append(merge, archived(module))
				merging.After = append(merging.After, name+".convert."+module)
			}
			merging.Command = docc(append(merge, "--output-path", merged, "--synthesized-landing-page-name", "Bitmeadow SDK", "--synthesized-landing-page-kind", "SDK")...)
			actions = append(actions, merging, task.Action{
				Name: name + ".site", After: []string{merging.Name},
				Command: docc("process-archive", "transform-for-static-hosting", merged, "--output-path", site, "--hosting-base-path", hostingBasePath),
			})
			if err := env.Execute(ctx, actions); err != nil {
				return nil, err
			}
			// These index the archive for DocC's own cross-archive linking, which
			// the hosted site never performs, and DocC numbers their entries in
			// hash order.
			for _, index := range []string{"link-hierarchy.json", "linkable-entities.json"} {
				if err := os.Remove(filepath.Join(site, index)); err != nil {
					return nil, err
				}
			}
			if err := nameWindows(site); err != nil {
				return nil, err
			}
			if err := validateSite(site, order); err != nil {
				return nil, err
			}
			output := filepath.Join(directory, "site.tar")
			return map[string]string{"site": output}, archive.Write(site, output)
		},
	})
}

// collect adds one package's symbols to those gathered under symbols, where
// each module has every platform's graphs and its articles, and adds the
// modules it documents, each with those it imports, to modules.
func collect(from, symbols, member string, modules map[string][]string) error {
	data, err := os.ReadFile(filepath.Join(from, surface.ModulesFile))
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	var documented map[string][]string
	if err := json.Unmarshal(data, &documented); err != nil {
		return err
	}
	for module, imports := range documented {
		for _, name := range append([]string{module}, imports...) {
			if _, known := documented[name]; !known || name != filepath.Base(name) {
				return fmt.Errorf("%s names the module %q, which it does not document", surface.ModulesFile, name)
			}
		}
		if _, known := modules[module]; !known {
			modules[module] = []string{}
		}
		for _, name := range imports {
			if !slices.Contains(modules[module], name) {
				modules[module] = append(modules[module], name)
			}
		}
		// Every platform's graph of a module has one name, so each keeps a
		// directory of its own. The articles are the module's.
		graphs := filepath.Join(symbols, module, "graphs", member)
		if err := os.MkdirAll(filepath.Dir(graphs), 0755); err != nil {
			return err
		}
		if err := os.Rename(filepath.Join(from, module), graphs); err != nil {
			return err
		}
		articles, kept := filepath.Join(graphs, module+".docc"), filepath.Join(symbols, module, module+".docc")
		if !isDirectory(articles) {
			continue
		}
		if isDirectory(kept) {
			err = os.RemoveAll(articles)
		} else {
			err = os.Rename(articles, kept)
		}
		if err != nil {
			return err
		}
	}
	return nil
}

func isDirectory(path string) bool {
	info, err := os.Stat(path)
	return err == nil && info.IsDir()
}

// transitive lists every documented module that module reaches through its
// imports.
func transitive(modules map[string][]string, module string) []string {
	seen := map[string]bool{}
	pending := slices.Clone(modules[module])
	for len(pending) > 0 {
		next := pending[len(pending)-1]
		pending = pending[:len(pending)-1]
		if !seen[next] {
			seen[next] = true
			pending = append(pending, modules[next]...)
		}
	}
	return slices.Sorted(maps.Keys(seen))
}

// conversionOrder places a module after those it imports, ties broken by
// name.
func conversionOrder(modules map[string][]string) ([]string, error) {
	if len(modules) == 0 {
		return nil, errors.New("no package documents a module")
	}
	var order []string
	for len(order) < len(modules) {
		next := ""
		for _, module := range slices.Sorted(maps.Keys(modules)) {
			if !slices.Contains(order, module) && !slices.ContainsFunc(modules[module], func(name string) bool { return !slices.Contains(order, name) }) {
				next = module
				break
			}
		}
		if next == "" {
			return nil, errors.New("the documented modules import each other in a cycle")
		}
		order = append(order, next)
	}
	return order, nil
}

// nameWindows gives Windows its name in the site's data. DocC knows no such
// platform and says so on each page of a declaration Windows has.
func nameWindows(site string) error {
	unknown, name := []byte(`"Unsupported OS: windows"`), []byte(`"Windows"`)
	return filepath.WalkDir(filepath.Join(site, "data"), func(path string, entry fs.DirEntry, err error) error {
		if err != nil || entry.IsDir() || filepath.Ext(path) != ".json" {
			return err
		}
		data, err := os.ReadFile(path)
		if err != nil || !bytes.Contains(data, unknown) {
			return err
		}
		return os.WriteFile(path, bytes.ReplaceAll(data, unknown, name), 0644)
	})
}

// validateSite requires a page for every documented module and keeps the
// version placeholder to HTML, the only files of it the publisher rewrites.
func validateSite(site string, modules []string) error {
	for _, module := range modules {
		page := filepath.Join(site, "documentation", strings.ToLower(module), "index.html")
		if _, err := os.Stat(page); err != nil {
			return fmt.Errorf("the site has no page for %s", module)
		}
	}
	placeholder := []byte(sdklayout.VersionPlaceholder)
	var misplaced []string
	err := filepath.WalkDir(site, func(path string, entry fs.DirEntry, err error) error {
		if err != nil || entry.IsDir() || filepath.Ext(path) == ".html" {
			return err
		}
		data, err := os.ReadFile(path)
		if err == nil && bytes.Contains(data, placeholder) {
			relative, _ := filepath.Rel(site, path)
			misplaced = append(misplaced, relative)
		}
		return err
	})
	if err != nil {
		return err
	}
	if len(misplaced) > 0 {
		slices.Sort(misplaced)
		return fmt.Errorf("the version placeholder appears outside HTML in %s", strings.Join(misplaced, ", "))
	}
	return nil
}
