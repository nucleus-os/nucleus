// Command nucleuspackage assembles a local CLI candidate without publishing it.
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
)

type artifact struct {
	Target string `json:"target"`
	File   string `json:"file"`
	Size   int64  `json:"size"`
	SHA256 string `json:"sha256"`
}

type manifest struct {
	Version   string     `json:"version"`
	Revision  string     `json:"revision"`
	Artifacts []artifact `json:"artifacts"`
}

func main() {
	version := flag.String("version", "", "canonical CLI version, e.g. v0.1.0-dev.1")
	out := flag.String("out", "../.nucleus/cli", "parent directory for versioned candidates")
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
	m := manifest{Version: version}
	for _, target := range []string{"linux/amd64", "darwin/arm64", "windows/amd64"} {
		system, arch, _ := strings.Cut(target, "/")
		name := "nucleus-" + system + "-" + arch
		if system == "windows" {
			name += ".exe"
		}
		path := filepath.Join(stage, name)
		cmd := exec.CommandContext(ctx, "go", "build", "-trimpath", "-buildvcs=true", "-mod=readonly",
			"-ldflags=-X main.version="+version, "-o", path, "./cmd/nucleus")
		cmd.Env = append(os.Environ(), "GOOS="+system, "GOARCH="+arch, "CGO_ENABLED=0", "GOFLAGS=", "GOPROXY=off")
		cmd.Stderr = os.Stderr
		if err := cmd.Run(); err != nil {
			return fmt.Errorf("build %s: %w", target, err)
		}
		info, err := buildinfo.ReadFile(path)
		if err != nil {
			return err
		}
		if err := m.check(info, target); err != nil {
			return err
		}
		if target == runtime.GOOS+"/"+runtime.GOARCH {
			cmd := exec.CommandContext(ctx, path, "--version", "--json")
			cmd.Dir = stage
			cmd.Path, err = filepath.Abs(path)
			if err != nil {
				return err
			}
			data, err := cmd.Output()
			if err != nil {
				return fmt.Errorf("start %s: %w", target, err)
			}
			var id struct{ Version, Revision, Target string }
			if json.Unmarshal(data, &id) != nil || id.Version != version || id.Revision != m.Revision || id.Target != target {
				return fmt.Errorf("unexpected %s identity: %s", target, data)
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

func (m *manifest) check(info *buildinfo.BuildInfo, target string) error {
	settings := map[string]string{}
	for _, s := range info.Settings {
		settings[s.Key] = s.Value
	}
	if info.Path != "github.com/nucleus-os/nucleus/collider/cmd/nucleus" ||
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

func describe(path, target string) (artifact, error) {
	f, err := os.Open(path)
	if err != nil {
		return artifact{}, err
	}
	defer f.Close()
	h := sha256.New()
	n, err := io.Copy(h, f)
	return artifact{target, filepath.Base(path), n, fmt.Sprintf("%x", h.Sum(nil))}, err
}
