// Package acquire fetches pinned inputs on the host before offline actions run.
// Every acquisition is content-addressed in the account cache, so checkouts
// share it and a rerun reads nothing from the network.
package acquire

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"syscall"

	"github.com/nucleus-os/nucleus/collider/internal/product"
)

var commitPattern = regexp.MustCompile(`^[0-9a-f]{40}$`)

// GitCommit makes one commit of a remote available in a shared bare repository
// and returns that repository. A commit hash names its whole tree, so the
// fetched objects are their own verification.
func GitCommit(ctx context.Context, remote, commit string) (string, error) {
	if !commitPattern.MatchString(commit) {
		return "", fmt.Errorf("invalid pinned commit %q for %s", commit, remote)
	}
	account, err := product.CacheRoot()
	if err != nil {
		return "", err
	}
	name := sha256.Sum256([]byte(remote))
	repository := filepath.Join(account, "git", hex.EncodeToString(name[:16]))
	if err := os.MkdirAll(filepath.Dir(repository), 0700); err != nil {
		return "", err
	}
	lock, err := os.OpenFile(repository+".lock", os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return "", err
	}
	defer lock.Close()
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX); err != nil {
		return "", err
	}
	if _, err := os.Stat(filepath.Join(repository, "HEAD")); err != nil {
		if _, err := git(ctx, "", "init", "--quiet", "--bare", repository); err != nil {
			return "", err
		}
	}
	if _, err := git(ctx, repository, "cat-file", "-e", commit+"^{commit}"); err == nil {
		return repository, nil
	}
	if _, err := git(ctx, repository, "fetch", "--quiet", "--depth=1", "--no-tags", remote, commit); err != nil {
		return "", fmt.Errorf("fetch %s at %s: %w", remote, commit, err)
	}
	if _, err := git(ctx, repository, "cat-file", "-e", commit+"^{commit}"); err != nil {
		return "", fmt.Errorf("%s did not provide commit %s", remote, commit)
	}
	return repository, nil
}

// Export writes the tree of a fetched commit to a new directory.
func Export(ctx context.Context, repository, commit, destination string) error {
	if err := os.MkdirAll(destination, 0755); err != nil {
		return err
	}
	archive := exec.CommandContext(ctx, "git", "--git-dir", repository, "archive", "--format=tar", commit)
	extract := exec.CommandContext(ctx, "tar", "-x", "-f", "-", "-C", destination)
	pipe, err := archive.StdoutPipe()
	if err != nil {
		return err
	}
	extract.Stdin = pipe
	var archiveErr, extractErr bytes.Buffer
	archive.Stderr, extract.Stderr = &archiveErr, &extractErr
	if err := extract.Start(); err != nil {
		return err
	}
	if err := archive.Run(); err != nil {
		_ = extract.Wait()
		return fmt.Errorf("export %s: %w: %s", commit, err, strings.TrimSpace(archiveErr.String()))
	}
	if err := extract.Wait(); err != nil {
		return fmt.Errorf("unpack %s: %w: %s", commit, err, strings.TrimSpace(extractErr.String()))
	}
	return nil
}

func git(ctx context.Context, repository string, args ...string) ([]byte, error) {
	if repository != "" {
		args = append([]string{"--git-dir", repository}, args...)
	}
	command := exec.CommandContext(ctx, "git", args...)
	command.Env = append(os.Environ(), "GIT_TERMINAL_PROMPT=0")
	var stderr bytes.Buffer
	command.Stderr = &stderr
	output, err := command.Output()
	if err != nil {
		return nil, fmt.Errorf("git %s: %w: %s", args[0], err, strings.TrimSpace(stderr.String()))
	}
	return output, nil
}
