package sdk

import (
	"archive/zip"
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/sdklayout"
)

// ExportSnapshot writes a prepared SDK source package and both native Skia
// artifacts as one deterministic tar. The tar is the reusable product;
// sdkrepo turns it into the versioned SwiftPM repository consumers resolve.
func ExportSnapshot(ctx context.Context, source, framework, linuxZIP, output string) error {
	output, err := filepath.Abs(output)
	if err != nil {
		return err
	}
	if _, err := os.Stat(filepath.Join(source, "Package.swift")); err != nil {
		return fmt.Errorf("read prepared SDK manifest: %w", err)
	}
	if _, err := os.Stat(filepath.Join(framework, "Info.plist")); err != nil {
		return fmt.Errorf("read Skia XCFramework metadata: %w", err)
	}
	staging, err := os.MkdirTemp(filepath.Dir(output), ".sdk-snapshot-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(staging)
	packageTree := filepath.Join(staging, "package")
	if err := os.CopyFS(packageTree, os.DirFS(source)); err != nil {
		return fmt.Errorf("copy SDK sources: %w", err)
	}
	// Apple frameworks can use relative version and header symlinks.
	copyFramework := exec.CommandContext(ctx, "cp", "-RP", framework, filepath.Join(packageTree, sdklayout.SkiaXCFramework))
	if output, err := copyFramework.CombinedOutput(); err != nil {
		return fmt.Errorf("copy SDK XCFramework: %w: %s", err, output)
	}
	if err := extractLinuxSkiaZIP(linuxZIP, packageTree); err != nil {
		return err
	}
	snapshotTar := filepath.Join(staging, "snapshot.tar")
	if err := archive.Write(packageTree, snapshotTar); err != nil {
		return err
	}
	return os.Rename(snapshotTar, output)
}

func extractLinuxSkiaZIP(file, destination string) error {
	archive, err := zip.OpenReader(file)
	if err != nil {
		return err
	}
	defer archive.Close()
	bundleRoot := filepath.Join(destination, sdklayout.LinuxSkiaBundle)
	if err := os.Mkdir(bundleRoot, 0755); err != nil {
		return err
	}
	for _, entry := range archive.File {
		name := strings.TrimSuffix(entry.Name, "/")
		if name == sdklayout.LinuxSkiaBundle && entry.FileInfo().IsDir() {
			continue
		}
		relative, ok := strings.CutPrefix(name, sdklayout.LinuxSkiaBundle+"/")
		if !ok || !filepath.IsLocal(relative) || filepath.ToSlash(filepath.Clean(relative)) != relative || relative == "." {
			return fmt.Errorf("invalid Skia archive path %q", entry.Name)
		}
		target := filepath.Join(bundleRoot, relative)
		if entry.FileInfo().IsDir() {
			if err := os.MkdirAll(target, 0755); err != nil {
				return err
			}
			continue
		}
		if !entry.Mode().IsRegular() {
			return fmt.Errorf("unexpected non-file in Skia archive: %s", entry.Name)
		}
		if err := extractZIPFile(entry, target); err != nil {
			return err
		}
	}
	if _, err := os.Stat(filepath.Join(bundleRoot, "info.json")); err != nil {
		return fmt.Errorf("read Linux Skia bundle metadata: %w", err)
	}
	return nil
}

func extractZIPFile(entry *zip.File, target string) error {
	if err := os.MkdirAll(filepath.Dir(target), 0755); err != nil {
		return err
	}
	input, err := entry.Open()
	if err != nil {
		return err
	}
	defer input.Close()
	file, err := os.OpenFile(target, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0644)
	if err != nil {
		return err
	}
	_, err = io.Copy(file, input)
	return errors.Join(err, file.Close())
}
