package sdk

import (
	"archive/zip"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
)

// extractBundleZip unpacks a binary download holding bundle at its root into
// the package.
func extractBundleZip(file, pkg, bundle string) error {
	reader, err := zip.OpenReader(file)
	if err != nil {
		return err
	}
	defer reader.Close()
	root := filepath.Join(pkg, bundle)
	if err := os.Mkdir(root, 0755); err != nil {
		return err
	}
	for _, entry := range reader.File {
		name := strings.TrimSuffix(entry.Name, "/")
		if name == bundle && entry.FileInfo().IsDir() {
			continue
		}
		relative, ok := strings.CutPrefix(name, bundle+"/")
		if !ok || !filepath.IsLocal(relative) || filepath.ToSlash(filepath.Clean(relative)) != relative || relative == "." {
			return fmt.Errorf("invalid %s archive path %q", bundle, entry.Name)
		}
		target := filepath.Join(root, relative)
		if entry.FileInfo().IsDir() {
			if err := os.MkdirAll(target, 0755); err != nil {
				return err
			}
			continue
		}
		if !entry.Mode().IsRegular() {
			return fmt.Errorf("unexpected non-file in %s archive: %s", bundle, entry.Name)
		}
		if err := extractZipFile(entry, target); err != nil {
			return err
		}
	}
	if _, err := os.Stat(filepath.Join(root, "info.json")); err != nil {
		return fmt.Errorf("read %s metadata: %w", bundle, err)
	}
	return nil
}

func extractZipFile(entry *zip.File, target string) error {
	if err := os.MkdirAll(filepath.Dir(target), 0755); err != nil {
		return err
	}
	input, err := entry.Open()
	if err != nil {
		return err
	}
	defer input.Close()
	mode := os.FileMode(0644)
	if entry.Mode()&0111 != 0 {
		mode = 0755
	}
	file, err := os.OpenFile(target, os.O_WRONLY|os.O_CREATE|os.O_EXCL, mode)
	if err != nil {
		return err
	}
	_, err = io.Copy(file, input)
	return errors.Join(err, file.Close())
}
