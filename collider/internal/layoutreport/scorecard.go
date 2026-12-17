package layoutreport

import (
	"bytes"
	"fmt"
	"slices"
)

type operation struct{ fixture, name string }
type limit struct{ p50, p99 int64 }
type score struct {
	times limit
	vs    map[string]string
}

// Only matched native comparisons enter the ranking. The historic view
// budgets are unpaired and the storage control has no vote.
type scorecard map[operation]score

func (scores scorecard) add(candidate distribution, reference, classification string) error {
	op := operation{candidate.Fixture, candidate.Operation}
	row, ok := scores[op]
	if !ok {
		row = score{limit{candidate.P50ns, candidate.P99ns}, map[string]string{}}
		scores[op] = row
	}
	if _, exists := row.vs[reference]; exists {
		return fmt.Errorf("duplicate reference %s for %v", reference, op)
	}
	row.vs[reference] = classification
	return nil
}

func (s score) verdict(grid bool) (string, error) {
	refs := []string{"taffy-unrounded", "taffy"}
	if !grid {
		refs = append(refs, "starlight", "yoga")
	}
	if len(refs) != len(s.vs) {
		return "", fmt.Errorf("expected references %v, got %v", refs, s.vs)
	}
	outcome := "faster"
	diagnostic := 0
	for _, ref := range refs {
		switch s.vs[ref] {
		case "diagnostic":
			diagnostic++
		case "slower":
			outcome = "slower"
		case "unresolved":
			if outcome == "faster" {
				outcome = "unresolved"
			}
		case "faster":
		default:
			return "", fmt.Errorf("missing or invalid comparison against %s", ref)
		}
	}
	if diagnostic == len(refs) {
		return "diagnostic", nil
	}
	if diagnostic != 0 {
		return "", fmt.Errorf("inconsistent trial counts")
	}
	return outcome, nil
}

func (scores scorecard) csv(host string, limits map[operation]limit) ([]byte, error) {
	var out bytes.Buffer
	fmt.Fprintln(&out, "host,fixture,operation,group,p50NS,p99NS,taffy-unrounded,taffy,starlight,yoga,combined,targetP50NS,targetP99NS,meetsBoth")
	var lines []string
	var common, grids, checked int
	for op, row := range scores {
		grid := op.fixture == "spans" || op.fixture == "tracks"
		verdict, err := row.verdict(grid)
		if err != nil {
			return nil, fmt.Errorf("%v: %w", op, err)
		}
		group := "common"
		if grid {
			group = "grid"
		}
		if verdict != "diagnostic" {
			if grid {
				grids++
			} else {
				common++
			}
		}
		budget := ",,"
		if target, ok := limits[op]; ok && verdict != "diagnostic" {
			checked++
			budget = fmt.Sprintf("%d,%d,%t", target.p50, target.p99, row.times.p50 <= target.p50 && row.times.p99 <= target.p99)
		}
		lines = append(lines, fmt.Sprintf("%s,%s,%s,%s,%d,%d,%s,%s,%s,%s,%s,%s\n",
			host, op.fixture, op.name, group, row.times.p50, row.times.p99,
			row.vs["taffy-unrounded"], row.vs["taffy"], row.vs["starlight"], row.vs["yoga"], verdict, budget))
	}
	if common != 36 || grids != 6 || checked != 38 || checked != len(limits) {
		return nil, fmt.Errorf("incomplete scorecard: %d common, %d grid, %d/%d live budgets", common, grids, checked, len(limits))
	}
	slices.Sort(lines)
	for _, line := range lines {
		out.WriteString(line)
	}
	return out.Bytes(), nil
}
