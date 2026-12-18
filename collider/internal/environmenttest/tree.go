// Package environmenttest gives a test the environment trees the account
// already holds. A test of Collider acquires nothing: one that needs a tree
// no build on this host has assembled yet is skipped, unless the caller
// asks every test to run. A qualification that someone names to run is no
// such test and assembles the tree it needs.
package environmenttest

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/cache"
	"github.com/nucleus-os/nucleus/collider/internal/environment"
)

// Assemble names the environment variable under which a test assembles a
// tree the account lacks instead of being skipped. CI's Collider check sets
// it: every test must run there, and the runner holds the files the trees
// are assembled from.
const Assemble = "COLLIDER_TEST_ASSEMBLE"

// Tree returns the account's copy of the tree the enclosing checkout
// declares and holds it until the test ends.
func Tree(t *testing.T, tree string) string {
	t.Helper()
	if os.Getenv(Assemble) != "" {
		return Provisioned(t, tree)
	}
	checkout, err := environment.Open(workspace(t))
	if err != nil {
		t.Fatal(err)
	}
	digest, err := checkout.Digest(tree)
	if err != nil {
		t.Fatal(err)
	}
	store, err := cache.Open(environment.Section)
	if err != nil {
		t.Fatal(err)
	}
	lease, found, err := store.Find(t.Context(), strings.TrimPrefix(digest, "sha256:"), func(entry string) bool {
		info, err := os.Stat(entry)
		return err == nil && info.IsDir()
	})
	if err != nil {
		t.Fatal(err)
	}
	if !found {
		t.Skipf("the account holds no %s: a build on this host assembles it", tree)
	}
	t.Cleanup(lease.Release)
	return lease.Path
}

// Provisioned returns the account's copy of a tree for a qualification
// that cannot be judged without it, and holds it until the test ends. It
// assembles the tree from the checkout's pins when the account holds none,
// as a task that reads the tree does, so a skipped run never stands for a
// passing one.
func Provisioned(t *testing.T, tree string) string {
	t.Helper()
	checkout, err := environment.Open(workspace(t))
	if err != nil {
		t.Fatal(err)
	}
	lease, err := checkout.Provision(t.Context(), tree, func() func(error) {
		t.Logf("assembling %s from its pins", tree)
		return func(error) {}
	})
	if err != nil {
		t.Fatalf("provision %s: %v", tree, err)
	}
	t.Cleanup(lease.Release)
	return lease.Path
}

// Trees returns what a task's environment reads its trees through, for a
// test that runs a recipe's commands: the account's copies of trees, held
// until the test ends.
func Trees(t *testing.T, trees ...string) func(context.Context, string) (string, error) {
	t.Helper()
	held := map[string]string{}
	for _, tree := range trees {
		held[tree] = Tree(t, tree)
	}
	return func(_ context.Context, tree string) (string, error) {
		path, ok := held[tree]
		if !ok {
			return "", fmt.Errorf("the test holds no %s", tree)
		}
		return path, nil
	}
}

// workspace is the checkout that holds the test's package.
func workspace(t *testing.T) string {
	t.Helper()
	directory, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	for {
		if _, err := os.Stat(filepath.Join(directory, environment.LockFile)); err == nil {
			return directory
		}
		parent := filepath.Dir(directory)
		if parent == directory {
			t.Fatalf("no checkout holds the working directory: none above it has %s", environment.LockFile)
		}
		directory = parent
	}
}
