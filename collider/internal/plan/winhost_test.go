package plan

import (
	"context"
	"runtime"
	"slices"
	"testing"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/role"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/task"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/winroot"
)

func TestWindowsSurveyOverlapsInstallationWithMicrosoftTrees(t *testing.T) {
	previous := windowsHost
	t.Cleanup(func() { windowsHost = previous })
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	ready := make(chan struct{})
	observed := make(chan string, 2)
	windowsHost = windows{
		system: func() string { return "windows" },
		tree: func(b role.Baseline, name string) (string, error) {
			if name == winroot.Swift {
				select {
				case <-ready:
				default:
					t.Error("observed Swift before installation finished")
				}
			} else {
				observed <- name
			}
			return b.Tool(name)
		},
	}
	facts, err := WindowsSurvey(role.Baseline{}, func() error {
		for range 2 {
			select {
			case <-observed:
			case <-ctx.Done():
				return ctx.Err()
			}
		}
		close(ready)
		return nil
	})
	if err != nil || len(facts) != 4 || facts[1].Name != winroot.Swift || !facts[1].Matches {
		t.Fatalf("survey after installation: %+v, %v", facts, err)
	}
}

// A toolset serviced under the version it has is another toolset: the host
// builds under keys of its own.
func TestAWindowsHostIsJudgedByWhatItsTreesHold(t *testing.T) {
	var baseline role.Baseline
	baseline.Go = runtime.Version()
	baseline.Windows.System = "windows-1"
	baseline.Windows.Swift = role.Pinned{Version: "6", Digest: "sha256:a"}
	baseline.Windows.Toolset = role.Pinned{Version: "14", Digest: "sha256:b"}
	baseline.Windows.SDK = role.Pinned{Version: "10", Digest: "sha256:c"}
	system, held := "windows-1", map[string]string{"swift": "6 sha256:a", "msvc": "14 sha256:b", "windows-sdk": "10 sha256:c"}
	previous := windowsHost
	t.Cleanup(func() { windowsHost = previous })
	windowsHost = windows{system: func() string { return system }, tree: func(_ role.Baseline, name string) (string, error) {
		if fact, ok := held[name]; ok {
			return fact, nil
		}
		return "", winroot.ErrMissing
	}}
	observed := func() (map[string]string, []string, error) {
		declared := map[string]string{"system": baseline.Windows.System, "swift": baseline.Windows.Swift.Fact(), "msvc": baseline.Windows.Toolset.Fact()}
		return observe(context.Background(), baseline, task.Task{Role: role.Windows, Tools: []string{"swift", "msvc"}}, declared, nil, nil)
	}
	if _, differences, err := observed(); err != nil || len(differences) != 0 {
		t.Fatalf("a host that holds the role differs: %v, %v", differences, err)
	}
	survey, err := WindowsSurvey(baseline, nil)
	if err != nil {
		t.Fatal(err)
	}
	for _, fact := range survey {
		if !fact.Matches {
			t.Errorf("%s does not match: %+v", fact.Name, fact)
		}
	}
	held["msvc"], system = "14 sha256:serviced", "windows-2"
	facts, differences, err := observed()
	if err != nil || facts["msvc"] != held["msvc"] || facts["system"] != system || facts["swift"] != held["swift"] || len(differences) != 2 {
		t.Fatalf("%v, %v, %v", facts, differences, err)
	}
	delete(held, "msvc")
	system = baseline.Windows.System
	// What CI built serves a host that lacks the toolset and cannot build.
	if facts, differences, err := observed(); err != nil || facts["msvc"] != "14 sha256:b" || len(differences) != 0 {
		t.Errorf("a host without the toolset: %v, %v, %v", facts, differences, err)
	}
	if facts, err := WindowsSurvey(baseline, nil); err != nil || !slices.ContainsFunc(facts, func(fact Fact) bool {
		return fact.Name == "msvc" && fact.Observed == "" && !fact.Matches
	}) {
		t.Errorf("setup does not report the missing toolset: %+v", facts)
	}
}
