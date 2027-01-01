package winroot

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/environmenttest"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/linuxroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/process"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/wincross"
)

func TestLinuxFrontend(t *testing.T) {
	env := &task.Env{Environment: environmenttest.Trees(t, linuxroot.Compile.Trees()...)}
	prepare := func(t *testing.T, dir string) compilerProbe {
		root, err := linuxroot.Compile.Root(t.Context(), env)
		if err != nil {
			t.Fatal(err)
		}
		return compilerProbe{
			command: process.Command{Root: root.Write(dir), Isolated: true, Env: linuxroot.SwiftVariables(), Dir: dir},
			tool:    func(name string) string { return linuxroot.SwiftBin + "/" + name },
			plugins: []string{"-plugin-path", linuxroot.SwiftRoot + "/usr/lib/swift/host/plugins"},
		}
	}
	t.Run("native", func(t *testing.T) { compareFrontends(t, prepare) })
	t.Run("windows", func(t *testing.T) {
		workspace, err := filepath.Abs("../../..")
		if err != nil {
			t.Fatal(err)
		}
		if _, err := os.Stat(filepath.Join(workspace, wincross.Directory)); os.IsNotExist(err) {
			t.Skip("no local Windows cross toolchain")
		} else if err != nil {
			t.Fatal(err)
		}
		compareFrontends(t, func(t *testing.T, dir string) compilerProbe {
			probe := prepare(t, dir)
			probe.layout = wincross.Layout()
			probe.command.Root.Binds = append(probe.command.Root.Binds, wincross.Bind(workspace))
			probe.command.Env = append(probe.command.Env, "INCLUDE="+strings.Join(probe.layout.Headers(), ";"))
			return probe
		})
	})
}
