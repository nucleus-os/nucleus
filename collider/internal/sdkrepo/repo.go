// Package sdkrepo turns an exported SDK snapshot into the Git repository
// SwiftPM resolves, as consumers of the published SDK do.
package sdkrepo

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
)

// Materialize extracts an exported snapshot tar into a bare Git
// repository tagged with the version derived from its tree.
func Materialize(ctx context.Context, snapshotTar, output string) (string, error) {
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
	repository := filepath.Join(staging, "bitmeadow-sdk.git")
	if err := archive.Extract(snapshotTar, packageTree); err != nil {
		return "", err
	}
	if _, err := git(ctx, "init", "--quiet", "--bare", "--initial-branch=main", repository); err != nil {
		return "", err
	}
	commit := func(args ...string) (string, error) {
		return git(ctx, append([]string{"--git-dir", repository, "--work-tree", packageTree}, args...)...)
	}
	if _, err := commit("add", "--all", "--force"); err != nil {
		return "", err
	}
	tree, err := commit("write-tree")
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
	message := "Bitmeadow SDK " + version
	if _, err := commit("commit", "--quiet", "-m", message); err != nil {
		return "", err
	}
	if _, err := commit("tag", "-m", message, version); err != nil {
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

func git(ctx context.Context, args ...string) (string, error) {
	command := exec.CommandContext(ctx, "git", args...)
	command.Env = []string{
		"PATH=" + os.Getenv("PATH"),
		"GIT_AUTHOR_NAME=Bitmeadow SDK", "GIT_AUTHOR_EMAIL=sdk@bitmeadow.cloud",
		"GIT_COMMITTER_NAME=Bitmeadow SDK", "GIT_COMMITTER_EMAIL=sdk@bitmeadow.cloud",
		"GIT_AUTHOR_DATE=2000-01-01T00:00:00Z", "GIT_COMMITTER_DATE=2000-01-01T00:00:00Z",
		"GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null",
	}
	output, err := command.CombinedOutput()
	if err != nil {
		return "", fmt.Errorf("write SDK snapshot repository: %w: %s", err, output)
	}
	return strings.TrimSpace(string(output)), nil
}
