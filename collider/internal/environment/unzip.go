package environment

import (
	"archive/zip"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
)

// unzip extracts a zip archive into a new directory, keeping what a tree
// records: regular files with their executable bit, directories and
// symbolic links. It refuses an entry that names a path outside the
// destination, itself or through a link, or is none of those.
func unzip(archive, destination string) error {
	reader, err := zip.OpenReader(archive)
	if err != nil {
		return err
	}
	defer reader.Close()
	if err := os.Mkdir(destination, 0755); err != nil {
		return err
	}
	root, err := os.OpenRoot(destination)
	if err != nil {
		return err
	}
	defer root.Close()
	for _, entry := range reader.File {
		path, mode := filepath.Clean(entry.Name), entry.Mode()
		switch {
		case mode.IsDir():
			if err := root.MkdirAll(path, 0755); err != nil {
				return err
			}
		case mode&fs.ModeSymlink != 0:
			target, err := linkTarget(entry)
			if err != nil {
				return err
			}
			if err := root.MkdirAll(filepath.Dir(path), 0755); err != nil {
				return err
			}
			if err := root.Symlink(filepath.FromSlash(string(target)), path); err != nil {
				return err
			}
		case mode.IsRegular():
			if err := root.MkdirAll(filepath.Dir(path), 0755); err != nil {
				return err
			}
			permissions := fs.FileMode(0644)
			if mode&0111 != 0 {
				permissions = 0755
			}
			if err := unzipFile(entry, root, path, permissions); err != nil {
				return err
			}
		default:
			return fmt.Errorf("%s is neither a file, a directory nor a link", entry.Name)
		}
	}
	return nil
}

func linkTarget(entry *zip.File) ([]byte, error) {
	content, err := entry.Open()
	if err != nil {
		return nil, err
	}
	defer content.Close()
	return io.ReadAll(content)
}

func unzipFile(entry *zip.File, root *os.Root, path string, permissions fs.FileMode) error {
	content, err := entry.Open()
	if err != nil {
		return err
	}
	defer content.Close()
	file, err := root.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, permissions)
	if err != nil {
		return err
	}
	if _, err := io.Copy(file, content); err != nil {
		file.Close()
		return fmt.Errorf("%s: %w", entry.Name, err)
	}
	return file.Close()
}
