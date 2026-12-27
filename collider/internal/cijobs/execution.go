package cijobs

import (
	"fmt"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/cirun"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
)

// Execution describes one host's share of verification. The enclosing plan
// owns the expected keys, including those of reused inputs. Publish is an
// upper bound. The executor must independently establish signing authority.
// Check is the job that tests Collider on the host, and empty when the host
// has none of those tests to run.
type Execution struct {
	Host
	Check   string            `json:"check"`
	Publish bool              `json:"publish"`
	Tasks   []string          `json:"tasks"`
	Imports map[string]string `json:"imports"`
}

// Executions projects the actual job assignment onto one allocation per
// role. Replay in catalog order so a peer wait always points at an earlier
// task, even when roles exchange products in both directions. Never wait for
// a whole peer job. A role with no task still owns its check, which the plan
// clears once it knows the role has no test to run.
func (s *Selection) Executions(jobs []Job, keys map[string]string, publish bool) ([]Execution, error) {
	var out []Execution
	hosts := map[string]int{}
	for _, name := range Roles() {
		hosts[name] = len(out)
		out = append(out, Execution{
			Host: Host{Role: name, Runner: Runners[name]}, Check: cirun.CheckJob(name),
			Publish: publish, Tasks: []string{}, Imports: map[string]string{},
		})
	}
	owners := map[string]string{}
	for _, job := range jobs {
		if runner, ok := Runners[job.Role]; !ok || runner != job.Runner {
			return nil, fmt.Errorf("invalid runner for %s", job.Name)
		}
		for name := range strings.FieldsSeq(job.Tasks) {
			t, exists := s.tasks[name]
			if !exists || t.Hardware != "" || s.planned[name] == plan.StateHit {
				return nil, fmt.Errorf("%s selected unplanned task %s", job.Name, name)
			}
			if owners[name] != "" {
				return nil, fmt.Errorf("multiple producers for %s", name)
			}
			if job.Role != s.home(t).Role {
				return nil, fmt.Errorf("%s cannot produce %s", job.Role, name)
			}
			owners[name] = job.Role
		}
	}
	for _, t := range s.catalog {
		if t.Hardware != "" {
			continue
		}
		// An input digest can be unknown until a missing product arrives.
		// Only the planner's waiting state can defer key derivation.
		state := s.planned[t.Name]
		switch state {
		case plan.StatePending, plan.StateHit:
			if keys[t.Name] == "" {
				return nil, fmt.Errorf("missing expected key for %s", t.Name)
			}
		case plan.StateWaiting:
			if keys[t.Name] != "" {
				return nil, fmt.Errorf("unexpected key for waiting task %s", t.Name)
			}
		default:
			return nil, fmt.Errorf("no hosted decision for %s (%q)", t.Name, state)
		}
		if state == plan.StateHit {
			continue
		}
		owner := owners[t.Name]
		if owner == "" {
			return nil, fmt.Errorf("no producer for %s", t.Name)
		}
		execution := &out[hosts[owner]]
		execution.Tasks = append(execution.Tasks, t.Name)
		pending := false
		for _, dep := range t.Needs {
			if peer := owners[dep]; peer != "" {
				pending = true
				if peer != owner {
					execution.Imports[dep] = peer
				}
			}
		}
		if state == plan.StateWaiting && !pending {
			return nil, fmt.Errorf("%s waits without a pending prerequisite", t.Name)
		}
	}
	return out, nil
}
