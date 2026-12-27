package cijobs

import (
	"maps"
	"reflect"
	"slices"
	"strings"
	"testing"

	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/cirun"
	"github.com/nucleus-os/nucleus/collider/internal/framework"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/role"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

func TestRoleReplay(t *testing.T) {
	graph := []task.Task{
		{Name: "generator", Role: role.MacOS},
		{Name: "library", Role: role.Linux, Needs: []string{"generator"}},
		{Name: "consumer", Role: role.MacOS, Needs: []string{"library"}},
		{Name: "test", Role: role.Linux, Group: "tests", Needs: []string{"library"}},
	}
	s, err := selection(graph, []plan.Result{
		{Task: "generator", State: plan.StatePending},
		{Task: "library", State: plan.StateWaiting},
		{Task: "consumer", State: plan.StateWaiting},
		{Task: "test", State: plan.StateWaiting},
	})
	if err != nil {
		t.Fatal(err)
	}
	jobs, err := s.Divide()
	if err != nil {
		t.Fatal(err)
	}
	keys := map[string]string{"generator": "resolved"}
	got, err := s.Executions(jobs, keys, false)
	if err != nil {
		t.Fatal(err)
	}
	for _, host := range got {
		if host.Publish || host.Check != cirun.CheckJob(host.Role) {
			t.Fatal(host)
		}
		switch host.Role {
		case role.MacOS:
			if !slices.Equal(host.Tasks, []string{"generator", "consumer"}) || !maps.Equal(host.Imports, map[string]string{"library": role.Linux}) {
				t.Fatal(host)
			}
		case role.Linux:
			if !slices.Equal(host.Tasks, []string{"library", "test"}) || !maps.Equal(host.Imports, map[string]string{"generator": role.MacOS}) {
				t.Fatal(host)
			}
		case role.Windows:
			if len(host.Tasks)+len(host.Imports) != 0 {
				t.Fatal(host)
			}
		}
	}
	merged := []Job{jobs[0], jobs[1]}
	merged[1].Tasks += " test"
	if replay, err := s.Executions(merged, keys, false); err != nil || !reflect.DeepEqual(got, replay) {
		t.Fatalf("regrouping changed assignments: %v, %v", replay, err)
	}
	for reason, invalid := range map[string][]Job{
		"multiple producers": append(slices.Clone(jobs), jobs[0]),
		"no producer":        jobs[1:],
		"cannot produce":     {{Role: role.Windows, Runner: Runners[role.Windows], Tasks: "generator"}},
		"unplanned task":     {{Role: role.Linux, Runner: Runners[role.Linux], Tasks: "*"}},
	} {
		if _, err := s.Executions(invalid, keys, false); err == nil || !strings.Contains(err.Error(), reason) {
			t.Errorf("%s: %v", reason, err)
		}
	}
	if _, err := s.Executions(jobs, nil, false); err == nil {
		t.Fatal("accepted missing key")
	}
}

func TestRoleReplayOnHostedCatalog(t *testing.T) {
	tasks := catalog.Tasks(framework.Release)
	for _, warm := range []bool{true, false} {
		keys := map[string]string{}
		var results []plan.Result
		for _, item := range tasks {
			if item.Hardware != "" {
				continue
			}
			state := plan.StateHit
			if !warm {
				state = plan.StatePending
				if len(item.Needs) != 0 {
					state = plan.StateWaiting
				}
			}
			if state != plan.StateWaiting {
				keys[item.Name] = "key-" + item.Name
			}
			results = append(results, plan.Result{Task: item.Name, State: state})
		}
		s, err := Select(tasks, results, catalog.Hosts)
		if err != nil {
			t.Fatal(err)
		}
		jobs, err := s.Divide()
		if err != nil {
			t.Fatal(err)
		}
		hosts, err := s.Executions(jobs, keys, true)
		if err != nil || len(hosts) != len(Runners) {
			t.Fatalf("hosts = %d, %v", len(hosts), err)
		}
		n := 0
		for _, h := range hosts {
			n += len(h.Tasks)
			t.Logf("%s warm=%t tasks=%d imports=%d", h.Role, warm, len(h.Tasks), len(h.Imports))
		}
		if warm && n != 0 || !warm && n != len(results) {
			t.Fatalf("warm=%t scheduled %d of %d", warm, n, len(results))
		}
	}
}

func TestNoSelfDependencyOrDuplicateTask(t *testing.T) {
	for _, graph := range [][]task.Task{
		{{Name: "self", Needs: []string{"self"}}},
		{{Name: "twice"}, {Name: "twice"}},
	} {
		if _, err := selection(graph, nil); err == nil {
			t.Fatal(graph)
		}
	}
}
