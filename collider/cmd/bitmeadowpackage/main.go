// Command bitmeadowpackage assembles a local CLI candidate without publishing it.
package main

import (
	"context"
	"crypto/sha256"
	"debug/buildinfo"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"

	"golang.org/x/mod/semver"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowinstall"
)

func main() {
	version := flag.String("version", "", "canonical CLI version, e.g. v0.1.0-dev.1")
	out := flag.String("out", "../.bitmeadow/cli", "parent directory for versioned candidates")
	flag.Parse()
	if flag.NArg() != 0 || *version == "" || semver.Canonical(*version) != *version {
		flag.Usage()
		os.Exit(2)
	}
	if err := assemble(context.Background(), *version, *out); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	fmt.Println(filepath.Join(*out, *version, "manifest.json"))
}

func assemble(ctx context.Context, version, out string) error {
	if err := os.MkdirAll(out, 0755); err != nil {
		return err
	}
	dest := filepath.Join(out, version)
	if _, err := os.Lstat(dest); !os.IsNotExist(err) {
		return fmt.Errorf("need an unused candidate path: %s", dest)
	}
	stage, err := os.MkdirTemp(out, ".candidate-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(stage)
	m := bitmeadowinstall.Manifest{Version: version}
	for _, target := range []string{"linux/amd64", "darwin/arm64", "windows/amd64"} {
		system, arch, _ := strings.Cut(target, "/")
		name := "bitmeadow-" + system + "-" + arch
		if system == "windows" {
			name += ".exe"
		}
		path := filepath.Join(stage, name)
		cmd := exec.CommandContext(ctx, "go", "build", "-trimpath", "-buildvcs=true", "-mod=readonly",
			"-ldflags=-X main.version="+version, "-o", path, "./cmd/bitmeadow")
		cmd.Env = append(os.Environ(), "GOOS="+system, "GOARCH="+arch, "CGO_ENABLED=0", "GOFLAGS=", "GOPROXY=off")
		cmd.Stderr = os.Stderr
		if err := cmd.Run(); err != nil {
			return fmt.Errorf("build %s: %w", target, err)
		}
		info, err := buildinfo.ReadFile(path)
		if err != nil {
			return err
		}
		if err := check(&m, info, target); err != nil {
			return err
		}
		if target == runtime.GOOS+"/"+runtime.GOARCH {
			if err := bitmeadowinstall.VerifyIdentity(ctx, path, m); err != nil {
				return err
			}
		}
		a, err := describe(path, target)
		if err != nil {
			return err
		}
		m.Artifacts = append(m.Artifacts, a)
	}
	data, err := json.MarshalIndent(m, "", "  ")
	if err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(stage, "manifest.json"), append(data, '\n'), 0644); err != nil {
		return err
	}
	return os.Rename(stage, dest)
}

func check(m *bitmeadowinstall.Manifest, info *buildinfo.BuildInfo, target string) error {
	settings := map[string]string{}
	for _, s := range info.Settings {
		settings[s.Key] = s.Value
	}
	if info.Path != "github.com/bitmeadowhq/bitmeadow/collider/cmd/bitmeadow" ||
		settings["GOOS"]+"/"+settings["GOARCH"] != target || settings["CGO_ENABLED"] != "0" {
		return fmt.Errorf("unexpected executable for %s", target)
	}
	revision := settings["vcs.revision"]
	if revision == "" || settings["vcs.modified"] != "false" {
		return fmt.Errorf("candidate requires a clean Git checkout with revision metadata")
	}
	if m.Revision != "" && revision != m.Revision {
		return fmt.Errorf("source revision changed while building %s", target)
	}
	m.Revision = revision
	return nil
}

func describe(path, target string) (bitmeadowinstall.Artifact, error) {
	f, err := os.Open(path)
	if err != nil {
		return bitmeadowinstall.Artifact{}, err
	}
	defer f.Close()
	h := sha256.New()
	n, err := io.Copy(h, f)
	return bitmeadowinstall.Artifact{Target: target, File: filepath.Base(path), Size: n, SHA256: fmt.Sprintf("%x", h.Sum(nil))}, err
}
