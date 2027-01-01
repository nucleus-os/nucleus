package main

import (
	"context"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/catalog"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/release"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkformat"
)

// A history is the public versions of the SDK and the tree of each, read
// from a clone of its repository.
type history struct {
	repository string
	// versions are oldest first.
	versions []string
}

// publicHistory clones the public SDK repository under directory. Its
// binaries are releases' downloads, so the clone is small.
func publicHistory(ctx context.Context, directory string, log io.Writer) (*history, error) {
	versions, err := publicVersions(ctx)
	if err != nil {
		return nil, err
	}
	past := &history{repository: filepath.Join(directory, "public.git")}
	for _, version := range versions {
		past.versions = append(past.versions, version.Version)
	}
	clone := exec.CommandContext(ctx, "git", "clone", "--quiet", "--bare", "https://github.com/"+sdkformat.Repository+".git", past.repository)
	clone.Stderr = log
	if err := clone.Run(); err != nil {
		return nil, fmt.Errorf("fetch the public SDK versions: %w", err)
	}
	return past, nil
}

// git runs without the user's file system monitor. A checkout into a directory
// of its own would wait for a monitor of that directory, which never answers.
func (past *history) git(ctx context.Context, args ...string) (string, error) {
	out, err := exec.CommandContext(ctx, "git", append([]string{"-c", "core.fsmonitor=false", "--git-dir", past.repository}, args...)...).Output()
	return string(out), err
}

// latest is the newest version, and empty when there is none.
func (past *history) latest() string {
	if len(past.versions) == 0 {
		return ""
	}
	return past.versions[len(past.versions)-1]
}

// carrying is the newest version that carries platform, and empty when none
// does.
func (past *history) carrying(ctx context.Context, platform catalog.Platform) (string, error) {
	for _, version := range slices.Backward(past.versions) {
		found, err := past.git(ctx, "ls-tree", "--name-only", version, "--", platform.Witness())
		if err != nil {
			return "", fmt.Errorf("read the tree of %s: %w", version, err)
		}
		if strings.TrimSpace(found) != "" {
			return version, nil
		}
	}
	return "", nil
}

// interfaces writes the interfaces a version records below directory, as its
// package holds them, and returns the package's directory.
func (past *history) interfaces(ctx context.Context, version, directory string) (string, error) {
	tree := filepath.Join(directory, version)
	if err := os.MkdirAll(tree, 0755); err != nil {
		return "", err
	}
	if _, err := past.git(ctx, "--work-tree", tree, "checkout", version, "--", "abi"); err != nil {
		return "", fmt.Errorf("read the interfaces of %s: %w", version, err)
	}
	return tree, nil
}

// tell adds to each omission the newest version that carries its platform.
func (past *history) tell(ctx context.Context, omissions []sdkformat.Omission) error {
	for index := range omissions {
		for _, platform := range catalog.Platforms {
			if platform.Title != omissions[index].Platform {
				continue
			}
			var err error
			if omissions[index].Newest, err = past.carrying(ctx, platform); err != nil {
				return err
			}
		}
	}
	return nil
}

// breaks lists what the unpacked package candidate breaks for a client of
// each platform. A platform's interfaces are compared with those of the
// newest version that carries it, which a version in between may have left
// out. Leaving out a platform the newest version carries is a break too.
func (past *history) breaks(ctx context.Context, digester, candidate, scratch string) ([]string, error) {
	latest := past.latest()
	var list []string
	compared := map[string][]catalog.Platform{}
	for _, platform := range catalog.Platforms {
		version, err := past.carrying(ctx, platform)
		if err != nil {
			return nil, err
		}
		_, err = os.Stat(filepath.Join(candidate, platform.Witness()))
		switch {
		case err == nil && version != "" && !platform.Installed():
			compared[version] = append(compared[version], platform)
		case os.IsNotExist(err) && version == latest && latest != "":
			list = append(list, platform.Title+" is left out")
		case err != nil && !os.IsNotExist(err):
			return nil, err
		}
	}
	for _, version := range slices.Backward(past.versions) {
		platforms := compared[version]
		if len(platforms) == 0 {
			continue
		}
		previous, err := past.interfaces(ctx, version, scratch)
		if err != nil {
			return nil, err
		}
		var targets, titles []string
		for _, platform := range platforms {
			targets, titles = append(targets, platform.Target), append(titles, platform.Title)
		}
		found, err := release.Breaks(ctx, digester, previous, candidate, targets)
		if err != nil {
			return nil, err
		}
		for _, text := range found {
			if version != latest {
				text += fmt.Sprintf(" since %s, the last version for %s", version, strings.Join(titles, " and "))
			}
			list = append(list, text)
		}
	}
	return list, nil
}
