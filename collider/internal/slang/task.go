// Package slang acquires the host compiler independently of shader inputs.
package slang

import (
	"archive/zip"
	"context"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/identity"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
)

const (
	Bundle   = "BitmeadowSlang.artifactbundle"
	Version  = "2026.24.1"
	Linux    = "slang.linux-x86_64"
	checksum = "57f3bcc1bea8453d0c1c6e760dcea1ade7c710c21d71da774fc78e2cb2de7800"
	url      = "https://github.com/shader-slang/slang/releases/download/v" + Version + "/slang-" + Version + "-linux-x86_64-glibc-2.28.zip"
)

// Release is one pinned upstream archive.
type Release struct{ URL, SHA256 string }

// LinuxRelease is the archive the browser SDK's builder fetches itself.
var LinuxRelease = Release{url, checksum}

func Compiler() task.Task {
	return task.Task{
		Name: Linux, Recipe: identity.Module + "/internal/slang",
		Outputs: []string{"archive"},
		Inputs: func(context.Context, *task.Env) (identity.Inputs, error) {
			return identity.Inputs{Arguments: []string{url, checksum}}, nil
		},
		Run: func(ctx context.Context, env *task.Env, directory string) (map[string]string, error) {
			file := filepath.Join(directory, "slang.zip")
			if err := acquire.Download(ctx, url, checksum, file); err != nil {
				return nil, err
			}
			root := filepath.Join(directory, Bundle)
			if err := stage(file, root); err != nil {
				return nil, err
			}
			output := root + ".zip"
			if err := archive.WriteZip(root, output); err != nil {
				return nil, err
			}
			return map[string]string{"archive": output}, nil
		},
	}
}

// Preserve the executable's relative library search path and upstream terms.
func stage(file, root string) error {
	reader, err := zip.OpenReader(file)
	if err != nil {
		return err
	}
	defer reader.Close()
	for _, entry := range reader.File {
		name := entry.Name
		if !entry.Mode().IsRegular() || !filepath.IsLocal(name) {
			continue
		}
		if name != "bin/slangc" && name != "lib/libslang-compiler.so.0."+Version &&
			name != "lib/libslang-glslang-"+Version+".so" &&
			name != "LICENSE" && !strings.HasPrefix(name, "LICENSES/") && !strings.HasPrefix(name, "third-party-notices/") {
			continue
		}
		path := filepath.Join(root, name)
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			return err
		}
		src, err := entry.Open()
		if err != nil {
			return err
		}
		dest, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, entry.Mode().Perm())
		if err != nil {
			src.Close()
			return err
		}
		_, err = io.Copy(dest, src)
		src.Close()
		closed := dest.Close()
		if err != nil {
			return err
		}
		if closed != nil {
			return closed
		}
	}
	metadata := fmt.Sprintf(`{"schemaVersion":"1.0","artifacts":{"slangc":{"type":"executable","version":"%s","variants":[{"path":"bin/slangc","supportedTriples":["x86_64-unknown-linux-gnu"]}]}}}`, Version)
	return os.WriteFile(filepath.Join(root, "info.json"), []byte(metadata), 0644)
}
