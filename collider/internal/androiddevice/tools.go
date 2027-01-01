package androiddevice

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
)

// Tool pins an Android repository ZIP and its destination under the SDK.
type Tool struct{ Path, SHA256, Dir string }

// PlatformTools pins the Linux ADB distribution used by the emulator and CLI.
func PlatformTools() Tool {
	return Tool{Path: "platform-tools_r37.0.0-linux.zip", SHA256: "198ae156ab285fa555987219af237b31102fefe8b9d2bc274708a8d4f2865a07", Dir: ""}
}

// WithSDK assembles a temporary SDK from verified archive leases. The caller
// selects the extracted cache and supplies the digest-checking download operation.
// All links disappear before the corresponding cache leases are released.
func WithSDK(ctx context.Context, dir string, store cache.Store, tools []Tool, fetch func(context.Context, string, string) (cache.Lease, error), use func(string) error) (result error) {
	sdk, err := os.MkdirTemp(dir, "sdk-")
	if err != nil {
		return err
	}
	var leases []cache.Lease
	defer func() {
		result = errors.Join(result, os.RemoveAll(sdk))
		for _, lease := range leases {
			lease.Release()
		}
	}()
	for _, tool := range tools {
		if tool.Dir != "" && !filepath.IsLocal(tool.Dir) {
			return fmt.Errorf("invalid SDK path %q", tool.Dir)
		}
		if err := os.MkdirAll(filepath.Join(sdk, tool.Dir), 0755); err != nil {
			return err
		}
		entry, err := store.Use(ctx, tool.SHA256, func(path string) bool { info, err := os.Stat(path); return err == nil && info.IsDir() }, func(staging string) error {
			lease, err := fetch(ctx, "https://dl.google.com/android/repository/"+tool.Path, tool.SHA256)
			if err != nil {
				return err
			}
			defer lease.Release()
			out, err := exec.CommandContext(ctx, "unzip", "-q", lease.Path, "-d", staging).CombinedOutput()
			if err != nil {
				return fmt.Errorf("extract %s: %w: %s", tool.Path, err, out)
			}
			return nil
		})
		if err != nil {
			return err
		}
		leases = append(leases, entry)
		entries, err := os.ReadDir(entry.Path)
		if err != nil {
			return err
		}
		for _, child := range entries {
			if err := os.Symlink(filepath.Join(entry.Path, child.Name()), filepath.Join(sdk, tool.Dir, child.Name())); err != nil {
				return err
			}
		}
	}

	return use(sdk)
}
