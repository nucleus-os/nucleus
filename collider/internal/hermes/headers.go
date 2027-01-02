package hermes

import (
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

// stageHeaders writes include: the public headers of source, and the
// headers the compiler listed for a Static Hermes unit, which lie under
// source's include directory or among what the build in out generated.
func stageHeaders(source, out, listed, include string) error {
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
	data, err := os.ReadFile(listed)
	if err != nil {
		return err
	}
	own, generated := filepath.Join(source, "include")+string(filepath.Separator), out+string(filepath.Separator)
	for _, path := range prerequisites(string(data)) {
		var to string
		switch {
		case strings.HasPrefix(path, own):
			to = filepath.Join(include, strings.TrimPrefix(path, own))
		case strings.HasPrefix(path, generated):
			// The build's one generated header is included by name alone.
			to = filepath.Join(include, filepath.Base(path))
		default:
			// The compiler's and the system's headers stay where they are.
			continue
		}
		if err := copyFile(path, to, 0644); err != nil {
			return err
		}
	}
	return nil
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
