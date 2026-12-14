package fixture

import (
	"context"
	"crypto/sha256"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/cache"
)

const dawnHeaders = "gen/third_party/dawn/include"

// Hash every relative path and content digest, including generated headers.
func dawnDigest(dir string) (string, error) {
	h := sha256.New()
	hashFile := func(path string) error {
		f, err := os.Open(filepath.Join(dir, path))
		if err != nil {
			return err
		}
		defer f.Close()
		sum := sha256.New()
		if n, err := io.Copy(sum, f); err != nil {
			return err
		} else if n == 0 {
			return fmt.Errorf("empty Dawn output %s", path)
		}
		fmt.Fprintf(h, "%s\x00%x\n", path, sum.Sum(nil))
		return nil
	}
	if err := hashFile("dawn_combined.lib"); err != nil {
		return "", err
	}
	err := fs.WalkDir(os.DirFS(dir), dawnHeaders, func(name string, entry fs.DirEntry, err error) error {
		if err != nil || entry.IsDir() {
			return err
		}
		return hashFile(name)
	})
	return fmt.Sprintf("%x", h.Sum(nil)), err
}

func validDawn(dir string) bool {
	expected, err := os.ReadFile(dir + "/digest")
	if err != nil {
		return false
	}
	actual, err := dawnDigest(dir)
	return err == nil && actual == string(expected)
}

// Exercise cache validation without the SDK, a GPU or a network request.
func TestWindowsDawnIntegrity(t *testing.T) {
	for _, name := range []string{"dawn_combined.lib", dawnHeaders + "/dawn/webgpu.h"} {
		t.Run(filepath.Base(name), func(t *testing.T) {
			store := cache.At(t.TempDir())
			installs := 0
			use := func() string {
				t.Helper()
				lease, err := store.Use(t.Context(), "test", validDawn, func(stage string) error {
					installs++
					if err := os.MkdirAll(stage+"/"+dawnHeaders+"/dawn", 0700); err != nil {
						return err
					}
					for _, path := range []string{"dawn_combined.lib", dawnHeaders + "/dawn/webgpu.h"} {
						if err := os.WriteFile(stage+"/"+path, []byte("original"), 0600); err != nil {
							return err
						}
					}
					digest, err := dawnDigest(stage)
					if err != nil {
						return err
					}
					return os.WriteFile(stage+"/digest", []byte(digest), 0600)
				})
				if err != nil {
					t.Fatal(err)
				}
				defer lease.Release()
				return filepath.Join(lease.Path, name)
			}
			path := use()
			use()
			if installs != 1 {
				t.Fatal("intact product rebuilt")
			}
			if err := os.WriteFile(path, []byte("modified"), 0600); err != nil {
				t.Fatal(err)
			}
			data, err := os.ReadFile(use())
			if err != nil || string(data) != "original" || installs != 2 {
				t.Fatal("damaged product was reused")
			}
		})
	}
}

func buildDawn(ctx context.Context, root, flags, dest string) error {
	scratch, err := os.MkdirTemp(root, ".dawn-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(scratch)
	for _, args := range [][]string{{"gn", "gen", dependencyOutput, "--fail-on-unused-args", "--args=" + flags}, {"ninja", "-C", dependencyOutput, "-j12", "dawn_combined.lib"}} {
		if err := windowsDependencyCommand(ctx, root, scratch, "", args...); err != nil {
			return err
		}
	}
	if err := os.MkdirAll(filepath.Join(dest, filepath.Dir(dawnHeaders)), 0700); err != nil {
		return err
	}
	for _, path := range []string{"dawn_combined.lib", dawnHeaders} {
		if err := os.Rename(filepath.Join(scratch, path), filepath.Join(dest, path)); err != nil {
			return err
		}
	}
	digest, err := dawnDigest(dest)
	if err != nil {
		return err
	}
	return os.WriteFile(dest+"/digest", []byte(digest), 0600)
}

func windowsDependencyCommand(ctx context.Context, root, build, product string, args ...string) error {
	kit := dependencyRoot + "/ms/Windows Kits/10"
	source := dependencyRoot + "/native-dxc-" + windowsSkiaPin
	sandbox := []string{"--unshare-all", "--die-with-parent", "--ro-bind", "/usr", "/usr",
		"--symlink", "usr/bin", "/bin", "--symlink", "usr/lib", "/lib", "--symlink", "usr/lib64", "/lib64",
		"--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp", "--ro-bind", root, dependencyRoot,
		"--ro-bind", root + "/crt/Include/10.0.26100.0/ucrt", kit + "/Include/10.0.26100/ucrt",
		"--ro-bind", root + "/crt/Lib/10.0.26100.0/ucrt", kit + "/Lib/10.0.26100/ucrt",
		"--bind", build, dependencyOutput, "--chdir", source}
	if product != "" {
		sandbox = append(sandbox, "--ro-bind", product, "/dawn", "--ro-bind", build+"/consumer.gn", source+"/third_party/dawn/BUILD.gn")
	}
	cmd := exec.CommandContext(ctx, "bwrap", append(sandbox, args...)...)
	cmd.Env = []string{"PATH=" + dependencyRoot + "/native-tools:/usr/bin:/bin", "HOME=/tmp", "CMAKE_BUILD_PARALLEL_LEVEL=12", "PYTHONDONTWRITEBYTECODE=1", dependencyCompilerEnv}
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
	return cmd.Run()
}

func dawnProduct(t *testing.T, root, fixture string) string {
	t.Helper()
	for _, patch := range windowsGraphicsPatches {
		cmd := exec.CommandContext(t.Context(), "patch", "--dry-run", "--force", "-R", "-p1", "-i", fixture+"/"+patch)
		cmd.Dir = root + "/native-dxc-" + windowsSkiaPin
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("restage graphics dependencies with Acquire before building: %v\n%s", err, out)
		}
	}
	inputs := windowsDependencyInputs(t, root, fixture)
	key := windowsGraphicsKey(t, inputs)
	built := false
	lease, err := cache.At(root+"/dawn-products").Use(t.Context(), key, validDawn, func(stage string) error {
		built = true
		return buildDawn(t.Context(), root, inputs.Arguments[0], stage)
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(lease.Release)
	t.Logf("Dawn product %s built=%t", key, built)
	return lease.Path
}

func TestWindowsDawnReproducibility(t *testing.T) {
	if os.Getenv("NUCLEUS_WINDOWS_NATIVE") != "1" {
		t.Skip("independent Windows Dawn rebuild")
	}
	root := windowsRoot(t)
	fixture, err := filepath.Abs("testdata/windows/graphics")
	if err != nil {
		t.Fatal(err)
	}
	product := dawnProduct(t, root, fixture)
	fresh, err := os.MkdirTemp(root, ".repro-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(fresh)
	if err := buildDawn(t.Context(), root, windowsDawnInputs().Arguments[0], fresh); err != nil {
		t.Fatal(err)
	}
	expected, err := dawnDigest(product)
	if err != nil {
		t.Fatal(err)
	}
	actual, err := dawnDigest(fresh)
	if err != nil || actual != expected {
		t.Fatalf("Dawn product mismatch %s vs %s: %v", expected, actual, err)
	}
	t.Logf("Dawn product digest %s", actual)
}
