package main

import (
	"os"
	"os/exec"
	"strings"
	"testing"
)

func TestApplicationOnlyDependencies(t *testing.T) {
	const prefix = "github.com/nucleus-os/nucleus/collider/"
	for _, host := range []string{"linux/amd64", "darwin/arm64", "windows/amd64"} {
		t.Run(host, func(t *testing.T) {
			system, arch, _ := strings.Cut(host, "/")
			cmd := exec.CommandContext(t.Context(), "go", "list", "-mod=readonly", "-deps", ".")
			cmd.Env = append(os.Environ(), "GOOS="+system, "GOARCH="+arch, "CGO_ENABLED=0", "GOPROXY=off")
			out, err := cmd.CombinedOutput()
			if err != nil {
				t.Fatalf("resolve CLI packages: %v: %s", err, out)
			}
			for _, path := range strings.Fields(string(out)) {
				if relative, ok := strings.CutPrefix(path, prefix); ok {
					switch relative {
					case "cmd/nucleus", "internal/nucleusbuild", "internal/androidapp", "internal/androidlink", "internal/swiftpmstage":
					default:
						t.Errorf("review new CLI dependency %s", relative)
					}
				}
			}
		})
	}
}
