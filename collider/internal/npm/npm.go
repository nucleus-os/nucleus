// Package npm stages the registry packages a Bun lockfile pins, so a
// JavaScript tool runs offline against exactly the bytes the lockfile names.
package npm

import (
	"archive/tar"
	"compress/gzip"
	"context"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
)

// registry serves every package a lockfile leaves at the default registry.
const registry = "https://registry.npmjs.org"

// Package is one registry package at the place a lockfile installs it.
type Package struct {
	// Key is the lockfile's name for the installation: the package's name,
	// below the names of the packages whose node_modules hold it.
	Key           string
	Name, Version string
	// SHA512 is the tarball's digest in hexadecimal.
	SHA512 string
	// Dependencies are the names it requires.
	Dependencies []string
}

// Path is where the package installs below a node_modules directory.
func (p Package) Path() string {
	return filepath.FromSlash(strings.Join(names(p.Key), "/node_modules/"))
}

// URL is the tarball's address at the registry.
func (p Package) URL() string {
	return registry + "/" + p.Name + "/-/" + path.Base(p.Name) + "-" + p.Version + ".tgz"
}

// Lock is a Bun lockfile's installations by key.
type Lock struct {
	file     string
	packages map[string]json.RawMessage
}

// ReadLock reads bun.lock, the text lockfile.
func ReadLock(file string) (Lock, error) {
	data, err := os.ReadFile(file)
	if err != nil {
		return Lock{}, err
	}
	var parsed struct {
		Version  int                        `json:"lockfileVersion"`
		Packages map[string]json.RawMessage `json:"packages"`
	}
	if err := json.Unmarshal(strict(data), &parsed); err != nil {
		return Lock{}, fmt.Errorf("read %s: %w", file, err)
	}
	if parsed.Version != 1 {
		return Lock{}, fmt.Errorf("%s has lockfile version %d, and this reader knows version 1", file, parsed.Version)
	}
	return Lock{file: file, packages: parsed.Packages}, nil
}

// strict removes the trailing commas Bun writes, which JSON forbids.
func strict(data []byte) []byte {
	out := make([]byte, 0, len(data))
	quoted := false
	for i := 0; i < len(data); i++ {
		c := data[i]
		switch {
		case quoted:
			if c == '\\' && i+1 < len(data) {
				out = append(out, c, data[i+1])
				i++
				continue
			}
			quoted = c != '"'
		case c == '"':
			quoted = true
		case c == ',':
			next := i + 1
			for next < len(data) && strings.IndexByte(" \t\r\n", data[next]) >= 0 {
				next++
			}
			if next < len(data) && (data[next] == '}' || data[next] == ']') {
				continue
			}
		}
		out = append(out, c)
	}
	return out
}

// names splits a key into package names: a scope and its package are one.
func names(key string) []string {
	parts := strings.Split(key, "/")
	var joined []string
	for i := 0; i < len(parts); i++ {
		if strings.HasPrefix(parts[i], "@") && i+1 < len(parts) {
			joined = append(joined, parts[i]+"/"+parts[i+1])
			i++
			continue
		}
		joined = append(joined, parts[i])
	}
	return joined
}

// resolve is the key of the installation a package at key reads name from:
// the nearest node_modules that holds it, as Node resolves a module.
func (lock Lock) resolve(key, name string) (string, bool) {
	above := names(key)
	for depth := len(above); depth >= 0; depth-- {
		candidate := strings.Join(append(slices.Clone(above[:depth]), name), "/")
		if _, found := lock.packages[candidate]; found {
			return candidate, true
		}
	}
	return "", false
}

// read decodes the installation at key, which must come from the default
// registry with a SHA-512.
func (lock Lock) read(key string) (Package, error) {
	var fields []json.RawMessage
	if err := json.Unmarshal(lock.packages[key], &fields); err != nil {
		return Package{}, fmt.Errorf("%s: %s: %w", lock.file, key, err)
	}
	var identity, origin, integrity string
	var details struct {
		Dependencies map[string]string `json:"dependencies"`
	}
	if len(fields) != 4 ||
		json.Unmarshal(fields[0], &identity) != nil || json.Unmarshal(fields[1], &origin) != nil ||
		json.Unmarshal(fields[2], &details) != nil || json.Unmarshal(fields[3], &integrity) != nil || origin != "" {
		return Package{}, fmt.Errorf("%s: %s is not a package of the default registry", lock.file, key)
	}
	separator := strings.LastIndex(identity, "@")
	encoded, pinned := strings.CutPrefix(integrity, "sha512-")
	sum, err := base64.StdEncoding.DecodeString(encoded)
	if separator <= 0 || !pinned || err != nil {
		return Package{}, fmt.Errorf("%s: %s must name a version and a SHA-512", lock.file, key)
	}
	pinnedPackage := Package{
		Key: key, Name: identity[:separator], Version: identity[separator+1:], SHA512: hex.EncodeToString(sum),
	}
	for name := range details.Dependencies {
		pinnedPackage.Dependencies = append(pinnedPackage.Dependencies, name)
	}
	slices.Sort(pinnedPackage.Dependencies)
	return pinnedPackage, nil
}

// Closure returns the installations of roots, named as the lockfile's
// workspace root names them, and of everything they depend on, in key
// order. It follows dependencies alone: name a peer or an optional
// dependency a tool needs as a root.
func (lock Lock) Closure(roots ...string) ([]Package, error) {
	found := map[string]Package{}
	pending := slices.Clone(roots)
	for _, root := range roots {
		if _, present := lock.packages[root]; !present {
			return nil, fmt.Errorf("%s pins no %s", lock.file, root)
		}
	}
	for len(pending) > 0 {
		key := pending[len(pending)-1]
		pending = pending[:len(pending)-1]
		if _, seen := found[key]; seen {
			continue
		}
		pinned, err := lock.read(key)
		if err != nil {
			return nil, err
		}
		found[key] = pinned
		for _, name := range pinned.Dependencies {
			dependency, present := lock.resolve(key, name)
			if !present {
				return nil, fmt.Errorf("%s pins no %s, which %s requires", lock.file, name, key)
			}
			pending = append(pending, dependency)
		}
	}
	keys := make([]string, 0, len(found))
	for key := range found {
		keys = append(keys, key)
	}
	slices.Sort(keys)
	closure := make([]Package, len(keys))
	for i, key := range keys {
		closure[i] = found[key]
	}
	return closure, nil
}

// Install fetches each package and unpacks it at its path below modules, a
// node_modules directory.
func Install(ctx context.Context, packages []Package, modules string) error {
	return acquire.Each(ctx, packages, func(ctx context.Context, pinned Package) error {
		lease, err := acquire.Fetch(ctx, pinned.URL(), pinned.SHA512)
		if err != nil {
			return fmt.Errorf("acquire %s@%s: %w", pinned.Name, pinned.Version, err)
		}
		defer lease.Release()
		if err := unpack(lease.Path, filepath.Join(modules, pinned.Path())); err != nil {
			return fmt.Errorf("unpack %s@%s: %w", pinned.Name, pinned.Version, err)
		}
		return nil
	})
}

// unpack writes a registry tarball's files into directory. Every member
// sits below one top directory, which the registry names "package" and
// other publishers name freely, so the first component is dropped.
func unpack(tarball, directory string) error {
	file, err := os.Open(tarball)
	if err != nil {
		return err
	}
	defer file.Close()
	compressed, err := gzip.NewReader(file)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(directory, 0755); err != nil {
		return err
	}
	root, err := os.OpenRoot(directory)
	if err != nil {
		return err
	}
	defer root.Close()
	reader := tar.NewReader(compressed)
	for {
		header, err := reader.Next()
		if errors.Is(err, io.EOF) {
			return nil
		}
		if err != nil {
			return err
		}
		_, member, below := strings.Cut(path.Clean(header.Name), "/")
		if header.Typeflag != tar.TypeReg || !below {
			continue
		}
		member = filepath.FromSlash(member)
		if err := root.MkdirAll(filepath.Dir(member), 0755); err != nil {
			return err
		}
		mode := os.FileMode(0644)
		if header.Mode&0111 != 0 {
			mode = 0755
		}
		output, err := root.OpenFile(member, os.O_CREATE|os.O_EXCL|os.O_WRONLY, mode)
		if err != nil {
			return err
		}
		_, err = io.Copy(output, reader)
		if err := errors.Join(err, output.Close()); err != nil {
			return err
		}
	}
}
