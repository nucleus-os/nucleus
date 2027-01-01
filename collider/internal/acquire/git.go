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
	"runtime"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
)

var commitPattern = regexp.MustCompile(`^[0-9a-f]{40}$`)

// ExportCommit writes the tree of one commit of a remote to a new
// directory. The commit is fetched once into its own bare repository in the
// account cache; a commit hash names its whole tree, so the fetched objects
// are their own verification.
func ExportCommit(ctx context.Context, remote, commit, destination string) error {
	store, err := cache.Open("git")
	if err != nil {
		return err
	}
	lease, err := FetchCommit(ctx, store, remote, commit)
	if err != nil {
		return err
	}
	defer lease.Release()
	return export(ctx, lease.Path, commit, destination)
}

// FetchCommit leases the bare repository containing the pinned commit in
// the caller's store. It never resolves a branch or tag in place of a pin.
func FetchCommit(ctx context.Context, store cache.Store, remote, commit string) (cache.Lease, error) {
	if !commitPattern.MatchString(commit) {
		return cache.Lease{}, fmt.Errorf("invalid pinned commit %q for %s", commit, remote)
	}
	name := sha256.Sum256([]byte(remote))
	return store.Use(ctx, hex.EncodeToString(name[:12])+"-"+commit,
		func(repository string) bool {
			_, err := git(ctx, repository, "cat-file", "-e", commit+"^{commit}")
			return err == nil
		},
		func(repository string) error {
			if _, err := git(ctx, "", "init", "--quiet", "--bare", repository); err != nil {
				return err
			}
			if _, err := git(ctx, repository, "fetch", "--quiet", "--depth=1", "--no-tags", remote, commit); err != nil {
				return fmt.Errorf("fetch %s at %s: %w", remote, commit, err)
			}
			if _, err := git(ctx, repository, "cat-file", "-e", commit+"^{commit}"); err != nil {
				return fmt.Errorf("%s did not provide commit %s", remote, commit)
			}
			return nil
		})
}

// tar is the program that unpacks an archive. Git's shell on Windows finds
// its own before the system's, and that one takes a drive for a host's name.
func tar() string {
	if runtime.GOOS == "windows" {
		return filepath.Join(os.Getenv("SystemRoot"), "System32", "tar.exe")
	}
	return "tar"
}

func export(ctx context.Context, repository, commit, destination string) error {
	if err := os.MkdirAll(destination, 0755); err != nil {
		return err
	}
	archive := exec.CommandContext(ctx, "git", "--git-dir", repository, "archive", "--format=tar", commit)
	extract := exec.CommandContext(ctx, tar(), "-x", "-f", "-", "-C", destination)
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
