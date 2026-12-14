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
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/cache"
)

// Valve Proton Experimental, Steam app 1493710, public build 27263902.
// The runner affects execution only. Keep it outside the Windows SDK.
const experimentalTree = "82584c7e51e281d28599998248e630a9f13dc75fdc0f4d670b84014c7683b64b"

// Include every relative name, entry kind, executable bit and file or
// symlink payload. Never follow the default prefix's drive mappings.
func protonDigest(root string) (string, error) {
	hash := sha256.New()
	err := filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
		if err != nil || path == root {
			return err
		}
		name, err := filepath.Rel(root, path)
		if err != nil {
			return err
		}
		info, err := entry.Info()
		if err != nil {
			return err
		}
		fmt.Fprintf(hash, "%q %o ", name, info.Mode()&(fs.ModeType|0100))
		switch {
		case entry.IsDir():
			fmt.Fprintln(hash)
		case entry.Type()&fs.ModeSymlink != 0:
			target, err := os.Readlink(path)
			if err != nil {
				return err
			}
			fmt.Fprintf(hash, "%q\n", target)
		case info.Mode().IsRegular():
			file, err := os.Open(path)
			if err != nil {
				return err
			}
			defer file.Close()
			content := sha256.New()
			if _, err := io.Copy(content, file); err != nil {
				return err
			}
			fmt.Fprintf(hash, "%x\n", content.Sum(nil))
		default:
			return fmt.Errorf("unexpected Proton file %s", name)
		}
		return nil
	})
	return fmt.Sprintf("%x", hash.Sum(nil)), err
}

func useProton(ctx context.Context, store cache.Store, tree, source string) (cache.Lease, error) {
	valid := func(dir string) bool {
		digest, err := protonDigest(dir)
		return err == nil && digest == tree
	}
	return store.Use(ctx, tree, valid, func(stage string) error {
		if source == "" {
			return fmt.Errorf("Proton Experimental absent or damaged; run TestWindowsProton with NUCLEUS_WINDOWS_PROTON_SOURCE")
		}
		if !filepath.IsAbs(source) {
			return fmt.Errorf("expected absolute Proton Experimental source path")
		}
		if err := os.Mkdir(stage, 0700); err != nil {
			return err
		}
		// Import a restored depot. Leave Steam locks, Python caches, user
		// settings and the machine-specific fixup timestamp behind.
		cmd := exec.CommandContext(ctx, "cp", "-a", "--parents", "--reflink=auto",
			"LICENSE", "LICENSE.OFL", "PATENTS.AV1", "contrib", "filelock.py",
			"files/bin", "files/lib", "files/share", "proton", "proton_3.7_tracked_files",
			"steampipe_fixups.json", "steampipe_fixups.py", "toolmanifest.vdf",
			"user_settings.sample.py", "version", stage)
		cmd.Dir = source
		if out, err := cmd.CombinedOutput(); err != nil {
			return fmt.Errorf("import Proton: %w: %s", err, out)
		}
		digest, err := protonDigest(stage)
		if err != nil {
			return err
		}
		if digest != tree {
			return fmt.Errorf("unexpected Proton Experimental tree SHA-256 %s", digest)
		}
		return nil
	})
}

func leaseProton(t *testing.T, source string) string {
	t.Helper()
	// SDK provisioning installs windows-cross by atomic rename. Keep runner
	// installs beside it so either acquisition can run first.
	store := cache.At(filepath.Join(filepath.Dir(windowsRoot(t)), "windows-proton"))
	lease, err := useProton(t.Context(), store, experimentalTree, source)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(lease.Release)
	version, err := os.ReadFile(filepath.Join(lease.Path, "version"))
	if err != nil {
		t.Fatal(err)
	}
	t.Logf("Proton %s tree %s", strings.TrimSpace(string(version)), experimentalTree)
	return lease.Path
}

func TestWindowsProtonIntegrity(t *testing.T) {
	for _, change := range []string{"payload", "executable", "symlink", "extra"} {
		t.Run(change, func(t *testing.T) {
			root := t.TempDir()
			store := cache.At(root)
			must := func(err error) {
				t.Helper()
				if err != nil {
					t.Fatal(err)
				}
			}
			dir := filepath.Join(root, "fixture")
			must(os.Mkdir(dir, 0700))
			must(os.WriteFile(dir+"/proton", []byte("runner"), 0700))
			must(os.Symlink("proton", dir+"/link"))
			digest, err := protonDigest(dir)
			must(err)
			must(os.Rename(dir, filepath.Join(root, digest)))
			dir = filepath.Join(root, digest)
			lease, err := useProton(t.Context(), store, digest, "")
			must(err)
			lease.Release()
			switch change {
			case "payload":
				must(os.WriteFile(dir+"/proton", []byte("broken"), 0700))
			case "executable":
				must(os.Chmod(dir+"/proton", 0600))
			case "symlink":
				must(os.Remove(dir + "/link"))
				must(os.Symlink("./proton", dir+"/link"))
			case "extra":
				must(os.WriteFile(dir+"/user_settings.py", nil, 0600))
			}
			lease, err = useProton(t.Context(), store, digest, "")
			if err == nil {
				lease.Release()
				t.Fatal("accepted a changed runner")
			}
			if !strings.Contains(err.Error(), "absent or damaged") {
				t.Fatal(err)
			}
		})
	}
}

func TestWindowsProton(t *testing.T) {
	source := os.Getenv("NUCLEUS_WINDOWS_PROTON_SOURCE")
	if source == "" {
		t.Skip("optional Windows runner import")
	}
	leaseProton(t, source)
}

// Run the original failures independently of any SDK or compiler changes.
func TestWindowsSchedulingReplay(t *testing.T) {
	if os.Getenv("NUCLEUS_WINDOWS_SCHEDULING_REPLAY") != "1" {
		t.Skip("optional replay of preserved scheduling binaries")
	}
	root := windowsRoot(t)
	for _, probe := range []struct{ name, digest, marker string }{
		{"Scheduling", "026c6e151163c9f92cb987cbb103c651267be03e67874b684b04444dff8d8a45", "Cancellation completed"},
		{"DispatchPort", "be5a2b626c6f9550b69f235d85530d713f30076e0772c2ce14aaca6de803b0d0", "Async control completed"},
	} {
		t.Run(probe.name, func(t *testing.T) {
			exe := filepath.Join(root, "scheduling", probe.name, "static.exe")
			if digest := windowsFileDigest(t, exe); digest != probe.digest {
				t.Fatalf("unexpected %s SHA-256 %s", probe.name, digest)
			}
			t.Logf("PE SHA-256 %s", probe.digest)
			runProton(t, exe, root+"/runtime", 0, probe.marker)
		})
	}
}
