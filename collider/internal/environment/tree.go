package environment

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"
)

// Tree declares one tree of the environment: the packages it is assembled
// from and the configuration their maintainer scripts would have written.
type Tree struct {
	// Over names the trees this one is mounted over. Its closure leaves
	// their packages out, so it is never mounted without them.
	Over []string `json:"over,omitempty"`
	// Packages are the packages the tree is for. Their dependencies follow.
	Packages []string `json:"packages"`
	// Links are symbolic links the tree adds, such as the one an
	// alternative selects, by path beneath the tree.
	Links map[string]string `json:"links,omitempty"`
	// Files are files the tree adds, by path beneath the tree.
	Files map[string]string `json:"files,omitempty"`
}

// Development returns the packages the frameworks compile and link against,
// as the declaration names them: the compiler tree's and the native
// tree's. A root holds the pinned ones. A compiler that runs on the host
// itself, as the editor's does, reads the host's own installation of them.
func (declaration Declaration) Development() []string {
	return slices.Concat(declaration.Trees["compiler"].Packages, declaration.Trees["native"].Packages)
}

// Pin fixes one package of a tree by its bytes.
type Pin struct {
	Name    string `json:"name"`
	Version string `json:"version"`
	// Path is the package's path beneath the archive root.
	Path   string `json:"path"`
	SHA256 string `json:"sha256"`
	Size   int64  `json:"size"`
}

// Assemble writes a tree at root from its packages, in the order given, and
// then its declared links and files. archives holds each package's verified
// archive by name. Two assemblies from the same packages and declaration
// hold the same paths, contents, executable bits and links.
func (tree Tree) Assemble(packages []Pin, archives map[string]string, root string) error {
	if err := os.Mkdir(root, 0755); err != nil {
		return err
	}
	for _, pin := range packages {
		archive, ok := archives[pin.Name]
		if !ok {
			return fmt.Errorf("no archive of package %s", pin.Name)
		}
		if err := unpack(archive, root); err != nil {
			return err
		}
	}
	for _, name := range sortedKeys(tree.Links) {
		target, err := declared(root, name)
		if err != nil {
			return err
		}
		if err := os.Symlink(tree.Links[name], target); err != nil {
			return err
		}
	}
	for _, name := range sortedKeys(tree.Files) {
		target, err := declared(root, name)
		if err != nil {
			return err
		}
		if err := os.WriteFile(target, []byte(tree.Files[name]), 0644); err != nil {
			return err
		}
	}
	return nil
}

// declared is where a declared link or file goes. A declaration never
// replaces what a package installed: it names what no package provides.
func declared(root, name string) (string, error) {
	inside, ok := treePath(name)
	if !ok || inside != name {
		return "", fmt.Errorf("the tree declares %s, outside usr and etc", name)
	}
	target := filepath.Join(root, filepath.FromSlash(name))
	if _, err := os.Lstat(target); err == nil {
		return "", fmt.Errorf("the tree declares %s, which a package installs", name)
	}
	return target, os.MkdirAll(filepath.Dir(target), 0755)
}

func sortedKeys(entries map[string]string) []string {
	names := make([]string, 0, len(entries))
	for name := range entries {
		names = append(names, name)
	}
	slices.Sort(names)
	return names
}

// Resolve returns each declared tree's packages: the closure of the ones it
// names, without those of the trees it is mounted over.
func Resolve(index *Index, trees map[string]Tree) (map[string][]Pin, error) {
	resolved := map[string][]Pin{}
	for name, tree := range trees {
		// The trees beneath are mounted with this one, so what they chose
		// for a dependency is chosen for this tree too.
		var beneath []string
		for _, lower := range tree.Over {
			declared, ok := trees[lower]
			if !ok {
				return nil, fmt.Errorf("tree %s is over %s, which is not declared", name, lower)
			}
			// A tree names every tree beneath it, so what is mounted
			// with it is read from its own declaration.
			for _, further := range declared.Over {
				if !slices.Contains(tree.Over, further) {
					return nil, fmt.Errorf("tree %s is over %s, which is over %s: name every tree beneath it", name, lower, further)
				}
			}
			beneath = append(beneath, declared.Packages...)
		}
		lower, err := index.Closure(beneath)
		if err != nil {
			return nil, fmt.Errorf("tree %s: %w", name, err)
		}
		below := map[string]bool{}
		for _, entry := range lower {
			below[entry.Name] = true
		}
		closure, err := index.Closure(append(slices.Clone(tree.Packages), beneath...))
		if err != nil {
			return nil, fmt.Errorf("tree %s: %w", name, err)
		}
		pins := []Pin{}
		for _, entry := range closure {
			if !below[entry.Name] {
				pins = append(pins, Pin{Name: entry.Name, Version: entry.Version, Path: entry.Filename, SHA256: entry.SHA256, Size: entry.Size})
			}
		}
		resolved[name] = pins
	}
	return resolved, nil
}
