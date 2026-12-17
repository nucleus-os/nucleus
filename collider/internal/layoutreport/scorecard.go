package layoutreport

import (
	"bytes"
	"fmt"
	"slices"
	"strings"
)

type operation struct{ fixture, name string }
type limit struct{ p50, p99 int64 }
type score struct {
	times   limit
	vs      map[string]string
	fastest distribution
	phases  []limit
}

var solvePhases = []string{"mutation", "layout", "delivery", "afterDelivery"}

// Each card contains a single interval from one set of matched trials.
type scorecard map[operation]score

func (scores scorecard) add(candidate, ref distribution, classification string, stats map[key]distribution) error {
	op := operation{candidate.Fixture, candidate.Operation}
	row, ok := scores[op]
	if !ok {
		row = score{times: limit{candidate.P50ns, candidate.P99ns}, vs: map[string]string{}}
		if candidate.Metric == "solve" {
			for _, metric := range solvePhases {
				part := stats[key{op.fixture, op.name, metric, candidate.Engine}]
				if part.Count != candidate.Count {
					return fmt.Errorf("incomplete %s observations for %v", metric, op)
				}
				row.phases = append(row.phases, limit{part.P50ns, part.P99ns})
			}
		}
	}
	if row.fastest.Engine == "" || ref.P50ns < row.fastest.P50ns {
		row.fastest = ref
	}
	if _, exists := row.vs[ref.Engine]; exists {
		return fmt.Errorf("duplicate reference %s for %v", ref.Engine, op)
	}
	row.vs[ref.Engine] = classification
	scores[op] = row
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

func (scores scorecard) csv(host string, limits map[operation]limit, series comparison) ([]byte, error) {
	var out bytes.Buffer
	fmt.Fprint(&out, "host,fixture,operation,group,p50NS,p99NS,taffy-unrounded,taffy,starlight,yoga,combined,")
	if series == logical {
		fmt.Fprint(&out, "fastest,referenceP50NS,referenceP99NS")
		for _, metric := range solvePhases {
			fmt.Fprintf(&out, ",%sP50NS,%sP99NS", metric, metric)
		}
		fmt.Fprintln(&out)
	} else {
		fmt.Fprintln(&out, "targetP50NS,targetP99NS,meetsBoth")
	}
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
		tail := ",,"
		if series == logical {
			if op.name == "remove" || len(row.phases) != len(solvePhases) {
				return nil, fmt.Errorf("invalid solve intervals for %v", op)
			}
			tail = fmt.Sprintf("%s,%d,%d", row.fastest.Engine, row.fastest.P50ns, row.fastest.P99ns)
			for _, p := range row.phases {
				tail += fmt.Sprintf(",%d,%d", p.p50, p.p99)
			}
		} else if target, ok := limits[op]; ok && verdict != "diagnostic" {
			checked++
			tail = fmt.Sprintf("%d,%d,%t", target.p50, target.p99, row.times.p50 <= target.p50 && row.times.p99 <= target.p99)
		}
		lines = append(lines, fmt.Sprintf("%s,%s,%s,%s,%d,%d,%s,%s,%s,%s,%s,%s\n",
			host, op.fixture, op.name, group, row.times.p50, row.times.p99,
			row.vs["taffy-unrounded"], row.vs["taffy"], row.vs["starlight"], row.vs["yoga"], verdict, tail))
	}
	if series == logical {
		// Keep the three ranked removals visible without treating release
		// as a solve or applying a live budget to a partial operation.
		for op := range limits {
			if op.name == "remove" {
				lines = append(lines, fmt.Sprintf("%s,%s,remove,common,,,,,,,inapplicable%s\n", host, op.fixture, strings.Repeat(",", 3+2*len(solvePhases))))
				checked++
			}
		}
		if common != 33 || grids != 6 || checked != 3 {
			return nil, fmt.Errorf("incomplete solver scorecard: %d common, %d grid, %d removals", common, grids, checked)
		}
	} else if common != 36 || grids != 6 || checked != 38 || checked != len(limits) {
		return nil, fmt.Errorf("incomplete scorecard: %d common, %d grid, %d/%d live budgets", common, grids, checked, len(limits))
	}
	slices.Sort(lines)
	for _, line := range lines {
		out.WriteString(line)
	}
	return out.Bytes(), nil
}
