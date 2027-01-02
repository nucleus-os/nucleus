package hermes

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
)

// public are the header directories an embedder includes, and where each
// goes under include/: Hermes's API, JSI, and the configuration types both
// name.
var public = []struct{ from, to string }{
	{"API/hermes", "hermes"},
	{"API/jsi/jsi", "jsi"},
	{"public/hermes/Public", "hermes/Public"},
}

// roots are the source directories whose headers a compiler's listing may
// name, the more specific first. A header keeps its path below its root.
var roots = []string{"include", "API/jsi", "API", "public"}

// stageHeaders writes include: the public headers of source, and the
// headers each of the compiler's listings names, which lie under one of
// source's roots or among what the build in out generated.
func stageHeaders(source, out string, listed []string, include string) error {
	for _, directory := range public {
		from := filepath.Join(source, filepath.FromSlash(directory.from))
		entries, err := os.ReadDir(from)
		if err != nil {
			return err
		}
		for _, entry := range entries {
			if entry.IsDir() || filepath.Ext(entry.Name()) != ".h" {
				continue
			}
			to := filepath.Join(include, filepath.FromSlash(directory.to), entry.Name())
			if err := copyFile(filepath.Join(from, entry.Name()), to, 0644); err != nil {
				return err
			}
		}
	}
	generated := out + string(filepath.Separator)
	for _, listing := range listed {
		data, err := os.ReadFile(listing)
		if err != nil {
			return err
		}
		for _, path := range prerequisites(string(data)) {
			to := ""
			if strings.HasPrefix(path, generated) {
				// The build's one generated header is included by name alone.
				to = filepath.Join(include, filepath.Base(path))
			}
			for _, root := range roots {
				own := filepath.Join(source, filepath.FromSlash(root)) + string(filepath.Separator)
				if to == "" && strings.HasPrefix(path, own) {
					to = filepath.Join(include, strings.TrimPrefix(path, own))
				}
			}
			if to == "" {
				// The compiler's and the system's headers stay where they are.
				continue
			}
			if err := copyFile(path, to, 0644); err != nil {
				return err
			}
		}
	}
	return nil
}

// define makes every header under include that tests macro define it first,
// so the header reads the same whatever its includer defines.
func define(include, macro string) error {
	guard := []byte("#ifndef " + macro + "\n#define " + macro + "\n#endif\n")
	return filepath.WalkDir(include, func(path string, entry fs.DirEntry, err error) error {
		if err != nil || entry.IsDir() {
			return err
		}
		data, err := os.ReadFile(path)
		if err != nil || !bytes.Contains(data, []byte(macro)) {
			return err
		}
		return os.WriteFile(path, append(guard, data...), 0644)
	})
}

// prerequisites returns the files a compiler's dependency file lists after
// its target. A backslash continues a line and escapes a space in a path.
func prerequisites(rule string) []string {
	const space = "\x00"
	rule = strings.ReplaceAll(rule, "\\\n", " ")
	rule = strings.ReplaceAll(rule, `\ `, space)
	_, listed, found := strings.Cut(rule, ": ")
	if !found {
		return nil
	}
	paths := strings.Fields(listed)
	for i, path := range paths {
		paths[i] = strings.ReplaceAll(path, space, " ")
	}
	return paths
}

// copyFile writes a new file at to with from's bytes. A header two lists
// name is written once.
func copyFile(from, to string, mode fs.FileMode) error {
	if err := os.MkdirAll(filepath.Dir(to), 0755); err != nil {
		return err
	}
	input, err := os.Open(from)
	if err != nil {
		return err
	}
	defer input.Close()
	output, err := os.OpenFile(to, os.O_CREATE|os.O_EXCL|os.O_WRONLY, mode)
	if errors.Is(err, fs.ErrExist) {
		return nil
	}
	if err != nil {
		return fmt.Errorf("stage %s: %w", to, err)
	}
	_, err = io.Copy(output, input)
	return errors.Join(err, output.Close())
}
