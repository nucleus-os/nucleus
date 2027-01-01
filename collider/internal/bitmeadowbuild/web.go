package bitmeadowbuild

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
)

// WebResult identifies the static site and the exact SDK used to link it.
type WebResult struct {
	Site     string `json:"site"`
	SDK      string `json:"sdk"`
	Revision string `json:"revision"`
}

// BuildWeb builds an external application using only the browser archive
// named by the selected SDK commit. A local archive obeys the same checksum.
func BuildWeb(ctx context.Context, project, output, local string) (WebResult, error) {
	if output == "" {
		return WebResult{}, fmt.Errorf("Web builds require an output directory")
	}
	return webCommand(ctx, project, output, local, true)
}

// CheckWeb verifies the locked archive and its compiler inputs. Only an
// explicit installation request permits the check to acquire missing files.
func CheckWeb(ctx context.Context, project, local string, install bool) (WebResult, error) {
	return webCommand(ctx, project, "", local, install)
}

func webCommand(ctx context.Context, project, output, local string, install bool) (WebResult, error) {
	if runtime.GOOS != "linux" || runtime.GOARCH != "amd64" {
		return WebResult{}, fmt.Errorf("Web builds require Linux x86_64")
	}
	pin, err := Selection(project)
	if err != nil {
		return WebResult{}, err
	}
	root, err := os.UserCacheDir()
	if err != nil {
		return WebResult{}, err
	}
	root = filepath.Join(root, "bitmeadow-web")
	var store *cache.Store
	if install {
		git := cache.At(filepath.Join(root, "git"))
		store = &git
	}
	var data []byte
	c := selected(ctx)
	if c != nil {
		if local != "" {
			return WebResult{}, fmt.Errorf("--archive conflicts with the SDK override")
		}
		local = filepath.Join(c.dir, "BitmeadowWeb-wasm32.tar.gz")
		data, err = os.ReadFile(filepath.Join(c.dir, "package", "BitmeadowWeb.json"))
		root = c.tools
	} else {
		data, err = releaseDescriptor(ctx, project, pin, store, "BitmeadowWeb.json")
	}
	if err != nil {
		return WebResult{}, err
	}
	var desc struct{ Asset, SHA256 string }
	if err := json.Unmarshal(data, &desc); err != nil {
		return WebResult{}, err
	}
	if desc.Asset != "BitmeadowWeb-wasm32.tar.gz" || !digest.MatchString(desc.SHA256) {
		return WebResult{}, fmt.Errorf("invalid BitmeadowWeb.json at %s", pin.Revision)
	}
	if local == "" && !install {
		local = filepath.Join(root, "downloads", desc.SHA256)
	}
	if local == "" {
		url := source + "/releases/download/" + pin.Version + "/" + desc.Asset
		lease, err := acquire.FetchIn(ctx, cache.At(filepath.Join(root, "downloads")), url, desc.SHA256)
		if err != nil {
			return WebResult{}, err
		}
		defer lease.Release()
		local = lease.Path
	}
	temp, err := os.MkdirTemp("", "bitmeadow-web-*")
	if err != nil {
		return WebResult{}, err
	}
	defer os.RemoveAll(temp)
	sdk := filepath.Join(temp, "sdk")
	if err := unpackWeb(local, sdk, desc.SHA256); err != nil {
		return WebResult{}, err
	}
	args := []string{"-I", filepath.Join(sdk, "build.py"), "--cache", root, "--sdk-version", pin.Version, "--sdk-revision", pin.Revision}
	if c != nil {
		args = append(args, "--candidate-archive", local, "--candidate-sha256", desc.SHA256)
		pin = c.pin
	}
	if output == "" {
		args = append(args, "--doctor")
		if !install {
			args = append(args, "--offline")
		}
	} else {
		if !filepath.IsAbs(output) {
			output = filepath.Join(project, output)
		}
		args = append(args, "--output", output)
	}
	cmd := exec.CommandContext(ctx, "python3", args...)
	if c != nil {
		help := exec.CommandContext(ctx, "python3", "-I", filepath.Join(sdk, "build.py"), "--help")
		if out, err := help.Output(); err != nil || !bytes.Contains(out, []byte("--candidate-sha256")) {
			return WebResult{}, fmt.Errorf("this Web builder cannot verify candidates, choose a newer SDK build")
		}
	}
	if output == "" {
		cmd.Dir = project
		if log, err := cmd.CombinedOutput(); err != nil {
			return WebResult{}, fmt.Errorf("verify browser tools: %w: %s", err, log)
		}
		return WebResult{SDK: pin.Version, Revision: pin.Revision}, nil
	}
	cmd.Dir, cmd.Stdout, cmd.Stderr = project, os.Stderr, os.Stderr
	if err := cmd.Run(); err != nil {
		return WebResult{}, fmt.Errorf("build browser site: %w", err)
	}
	return WebResult{output, pin.Version, pin.Revision}, nil
}

// Verify a private snapshot so a replaced local path cannot change the
// builder between verification and extraction.
func unpackWeb(path, destination, sum string) error {
	src, err := os.Open(path)
	if err != nil {
		return err
	}
	defer src.Close()
	out, err := os.CreateTemp(filepath.Dir(destination), "browser-*.tar.gz")
	if err != nil {
		return err
	}
	defer os.Remove(out.Name())
	hash := sha256.New()
	_, err = io.Copy(io.MultiWriter(out, hash), src)
	if err := errors.Join(err, out.Close()); err != nil {
		return err
	}
	if fmt.Sprintf("%x", hash.Sum(nil)) != sum {
		return fmt.Errorf("Web archive does not match the selected SDK checksum")
	}
	return archive.Extract(out.Name(), destination)
}
