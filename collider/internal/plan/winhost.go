package plan

import (
	"path/filepath"
	"sync"

	"github.com/nucleus-os/nucleus/collider/internal/cache"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/winroot"
)

// windows reads what the Windows role asks of a host. A tree is read through
// once for the process, however many tasks name it. Tests substitute it.
type windows struct {
	system func() string
	tree   func(baseline role.Baseline, name string) (string, error)
}

var windowsHost = windows{system: winroot.System, tree: windowsTrees()}

func windowsTrees() func(role.Baseline, string) (string, error) {
	type reading struct {
		once sync.Once
		fact string
		err  error
	}
	var mu sync.Mutex
	readings := map[string]*reading{}
	return func(baseline role.Baseline, name string) (string, error) {
		declared, err := baseline.Tool(name)
		if err != nil {
			return "", err
		}
		mu.Lock()
		read := readings[name+" "+declared]
		if read == nil {
			read = new(reading)
			readings[name+" "+declared] = read
		}
		mu.Unlock()
		read.once.Do(func() {
			var installation winroot.Installation
			if installation, read.err = winroot.Locate(baseline); read.err != nil {
				return
			}
			var account string
			if account, read.err = cache.Root(); read.err == nil {
				read.fact, read.err = installation.Observe(name, filepath.Join(account, "windows-trees"))
			}
		})
		return read.fact, read.err
	}
}

// windowsSurvey compares the system and each declared tree with this host's.
// A tree the host lacks has nothing observed.
func windowsSurvey(baseline role.Baseline) []Fact {
	system := windowsHost.system()
	facts := []Fact{{Name: "system", Declared: baseline.Windows.System, Observed: system, Matches: system == baseline.Windows.System}}
	for _, name := range winroot.Tools {
		declared, err := baseline.Tool(name)
		if err != nil {
			continue
		}
		held, err := windowsHost.tree(baseline, name)
		if err != nil {
			held = ""
		}
		facts = append(facts, Fact{Name: name, Declared: declared, Observed: held, Matches: held == declared})
	}
	return facts
}
