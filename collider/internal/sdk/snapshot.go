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
	"strconv"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/sdklayout"
)

// ExportSnapshot writes a prepared SDK source package and both native Skia
// artifacts as one deterministic tar. The tar is the reusable product.
// MaterializeSnapshot turns it into the versioned local SwiftPM repository.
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

// MaterializeSnapshot extracts an exported snapshot tar into a bare Git
// repository tagged with the version derived from its tree.
func MaterializeSnapshot(ctx context.Context, snapshotTar, output string) (string, error) {
	output, err := filepath.Abs(output)
	if err != nil {
		return "", err
	}
	staging, err := os.MkdirTemp(filepath.Dir(output), ".sdk-snapshot-*")
	if err != nil {
		return "", err
	}
	defer os.RemoveAll(staging)
	packageTree := filepath.Join(staging, "package")
	repository := filepath.Join(staging, "nucleus-sdk.git")
	if err := archive.Extract(snapshotTar, packageTree); err != nil {
		return "", err
	}
	if _, err := snapshotGit(ctx, "init", "--quiet", "--bare", "--initial-branch=main", repository); err != nil {
		return "", err
	}
	git := func(args ...string) (string, error) {
		return snapshotGit(ctx, append([]string{"--git-dir", repository, "--work-tree", packageTree}, args...)...)
	}
	if _, err := git("add", "--all", "--force"); err != nil {
		return "", err
	}
	tree, err := git("write-tree")
	if err != nil {
		return "", err
	}
	if len(tree) < 8 {
		return "", fmt.Errorf("invalid SDK snapshot tree %q", tree)
	}
	patch, err := strconv.ParseUint(tree[:8], 16, 32)
	if err != nil {
		return "", err
	}
	version := fmt.Sprintf("0.9999.%d", patch)
	message := "Nucleus SDK " + version
	if _, err := git("commit", "--quiet", "-m", message); err != nil {
		return "", err
	}
	if _, err := git("tag", "-m", message, version); err != nil {
		return "", err
	}
	if err := os.RemoveAll(packageTree); err != nil {
		return "", err
	}
	if err := os.WriteFile(filepath.Join(staging, "version"), []byte(version+"\n"), 0644); err != nil {
		return "", err
	}
	if err := os.RemoveAll(output); err != nil {
		return "", err
	}
	return version, os.Rename(staging, output)
}

func snapshotGit(ctx context.Context, args ...string) (string, error) {
	command := exec.CommandContext(ctx, "git", args...)
	command.Env = []string{
		"PATH=" + os.Getenv("PATH"),
		"GIT_AUTHOR_NAME=Nucleus SDK", "GIT_AUTHOR_EMAIL=sdk@nucleus-os.org",
		"GIT_COMMITTER_NAME=Nucleus SDK", "GIT_COMMITTER_EMAIL=sdk@nucleus-os.org",
		"GIT_AUTHOR_DATE=2000-01-01T00:00:00Z", "GIT_COMMITTER_DATE=2000-01-01T00:00:00Z",
		"GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null",
	}
	output, err := command.CombinedOutput()
	if err != nil {
		return "", fmt.Errorf("write SDK snapshot repository: %w: %s", err, output)
	}
	return strings.TrimSpace(string(output)), nil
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
