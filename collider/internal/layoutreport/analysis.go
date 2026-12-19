package layoutreport

import (
	"bytes"
	"cmp"
	"encoding/csv"
	"fmt"
	"io"
	"os"
	"slices"
	"strconv"
	"strings"
)

type fields map[string]string
type rowID struct{ series, fixture, operation string }

func records(r io.Reader) ([]fields, error) {
	rows, err := csv.NewReader(r).ReadAll()
	if err != nil {
		return nil, err
	}
	if len(rows) < 2 {
		return nil, fmt.Errorf("empty table")
	}
	out := make([]fields, 0, len(rows)-1)
	for _, row := range rows[1:] {
		data := fields{}
		for i, name := range rows[0] {
			data[name] = row[i]
		}
		out = append(out, data)
	}
	return out, nil
}

func table(path string) ([]fields, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	return records(f)
}

func previous(data []byte, host, run, signature string) (map[rowID]fields, error) {
	if len(data) == 0 {
		return nil, nil
	}
	rows, err := records(bytes.NewReader(data))
	if err != nil {
		return nil, err
	}
	result := map[rowID]fields{}
	for _, r := range rows {
		id := rowID{r["series"], r["fixture"], r["operation"]}
		if r["host"] != host || r["signature"] != signature || r["run"] == "" || r["run"] == run || r["run"] != rows[0]["run"] || result[id] != nil {
			return nil, fmt.Errorf("duplicate or incompatible repeat %v", id)
		}
		result[id] = r
	}
	return result, nil
}

func number(v int64) string { return strconv.FormatInt(v, 10) }

// A win requires upper95 < -threshold. Treat noise and thresholds as
// fixed for this sensitivity calculation only.
func requiredSaving(upper, threshold int64) int64 {
	return max(0, upper+threshold+1)
}

func repeatedWin(old fields, verdict string) string {
	if old == nil {
		return ""
	}
	return strconv.FormatBool(old["classification"] == "faster" && verdict == "faster")
}

type probes map[key][]int64

var workMetrics = []string{
	"delivered", "frameWrites", "translatedFrames", "schedulerVisits", "hookCalls",
	"ancestorMarks", "dirtyChildInsertions", "frameRequests", "hostNotifications",
	"deliveryNs", "hooksNs", "arrangeNs", "geometryEffectsNs", "finishPassNs",
	"directFrames", "recipientChanges",
}
var adapterMetrics = []string{"syncNS", "solveReadbackNS", "diffNS"}

func (p probes) value(op operation, metric, engine string) string {
	if a := p[key{op.fixture, op.name, metric, engine}]; len(a) > 0 {
		return number(median(a))
	}
	return ""
}

func diagnostics(host string, files map[string]string) (probes, error) {
	p := probes{}
	for path, metrics := range map[string][]string{
		"layout.diagnose.work":           workMetrics,
		"benchmark.layout-views.adapter": adapterMetrics,
	} {
		rows, err := table(files[path])
		if err != nil {
			return nil, err
		}
		for _, r := range rows {
			if r["host"] != "" && r["host"] != host {
				return nil, fmt.Errorf("foreign probe %s", r["host"])
			}
			for _, metric := range metrics {
				if r[metric] == "" {
					continue
				}
				v, err := strconv.ParseInt(r[metric], 10, 64)
				if err != nil {
					return nil, err
				}
				k := key{r["fixture"], r["operation"], metric, r["engine"]}
				p[k] = append(p[k], v)
			}
		}
	}
	return p, nil
}

func analyze(host, run, signature string, prior []byte, files map[string]string) ([][]string, [][]string, error) {
	prev, err := previous(prior, host, run, signature)
	if err != nil {
		return nil, nil, err
	}
	p, err := diagnostics(host, files)
	if err != nil {
		return nil, nil, err
	}
	header := strings.Split("host,run,signature,series,fixture,operation,group,classification,priorRun,priorClassification,repeatedWin,p50NS,p99NS,targetP50NS,targetP99NS,meetsBoth,fastest,referenceP50NS,blockers,uniformSavingNS,largestStage,stageP50NS,splitApplyNS,applyExceedsReference,deliveryNS,afterDeliveryNS,optimisticOmissions", ",")
	for _, metric := range workMetrics {
		header = append(header, "probe."+metric)
	}
	header = append(header, "investigate")
	summary := [][]string{header}
	detail := [][]string{strings.Split("host,run,series,fixture,operation,reference,classification,referenceP50NS,lower95NS,upper95NS,thresholdNS,uniformSavingNS,omit,optimisticP50NS,optimisticP99NS,projectedLower95NS,projectedUpper95NS,clearsFixedThreshold,adapterSyncNS,adapterSolveReadbackNS,adapterDiffNS", ",")}
	split, err := readTimings(host, files["benchmark.layout-solve.summary"], files["benchmark.layout-solve.samples"], logical)
	if err != nil {
		return nil, nil, err
	}
	native, err := readTimings(host, files["benchmark.layout.summary"], files["benchmark.layout.samples"], live)
	if err != nil {
		return nil, nil, err
	}
	review := analysis{host, run, signature, native, split, p}
	for _, series := range []string{"retained", "views", "solve"} {
		prefix := "layout." + series + "."
		cards, err := table(files[prefix+"scorecard"])
		if err != nil {
			return nil, nil, err
		}
		pairs, err := table(files[prefix+"comparisons"])
		if err != nil {
			return nil, nil, err
		}
		refs := map[operation]map[string]fields{}
		for _, r := range pairs {
			op := operation{r["fixture"], r["operation"]}
			if refs[op] == nil {
				refs[op] = map[string]fields{}
			}
			if r["host"] != host || refs[op][r["reference"]] != nil {
				return nil, nil, fmt.Errorf("invalid pair %v", op)
			}
			refs[op][r["reference"]] = r
		}
		slices.SortFunc(cards, func(a, b fields) int {
			if a["fixture"] != b["fixture"] {
				return strings.Compare(a["fixture"], b["fixture"])
			}
			return strings.Compare(a["operation"], b["operation"])
		})
		for _, card := range cards {
			if card["combined"] == "inapplicable" {
				continue
			}
			op := operation{card["fixture"], card["operation"]}
			id := rowID{series, op.fixture, op.name}
			old := prev[id]
			if card["host"] != host || len(refs[op]) == 0 || prev != nil && (old == nil || old["group"] != card["group"]) {
				return nil, nil, fmt.Errorf("unmatched row %v", id)
			}
			delete(prev, id)
			line, rows, err := review.operation(id, card, old, refs[op])
			if err != nil {
				return nil, nil, err
			}
			delete(refs, op)
			summary = append(summary, line)
			detail = append(detail, rows...)
		}
		if len(refs) > 0 {
			return nil, nil, fmt.Errorf("unused comparisons %s", series)
		}
	}
	if len(prev) > 0 {
		return nil, nil, fmt.Errorf("unmatched repeat")
	}
	orderReview(summary)
	return summary, detail, nil
}

type analysis struct {
	host, run, signature string
	native, split        timings
	probes               probes
}

func (a analysis) operation(id rowID, card, old fields, refs map[string]fields) ([]string, [][]string, error) {
	series, op := id.series, operation{id.fixture, id.operation}
	var detail [][]string
	verdict := card["combined"]
	repeated := repeatedWin(old, verdict)
	line := []string{a.host, a.run, a.signature, series, op.fixture, op.name, card["group"], verdict, old["run"], old["classification"], repeated, card["p50NS"], card["p99NS"]}
	targets := []string{"", "", ""}
	if series == "retained" {
		targets = []string{card["targetP50NS"], card["targetP99NS"], card["meetsBoth"]}
	}
	line = append(line, targets...)
	c, t := live, a.native
	if series == "solve" {
		c, t = logical, a.split
	}
	stages := []string{"mutation", "layout"}
	if series == "retained" && op.name == "mount" {
		stages = append(stages, "construct")
	}
	// Removal has only a whole lifetime sample. Shared views do
	// not expose matching subintervals on both sides.
	if series == "views" || verdict == "diagnostic" || op.name == "remove" {
		stages = []string{""}
	}

	k := key{op.fixture, op.name, c.metric, c.engine}
	var largest string
	var duration, needed, best int64
	var fastest string
	var blockers []string
	failed := map[string]bool{}
	residuals := map[string]projection{}
	outcomes := score{vs: map[string]string{}}
	for _, engine := range []string{"taffy-unrounded", "taffy", "starlight", "yoga"} {
		r := refs[engine]
		if r == nil {
			continue
		}
		delete(refs, engine)
		if card[engine] != r["classification"] || r["p50NS"] != card["p50NS"] || r["metric"] != c.metric || r["engine"] != c.engine {
			return nil, nil, fmt.Errorf("inconsistent pair %v", id)
		}
		outcomes.vs[engine] = r["classification"]
		ref, e1 := strconv.ParseInt(r["referenceP50NS"], 10, 64)
		threshold, e2 := strconv.ParseInt(r["thresholdNS"], 10, 64)
		high, e3 := strconv.ParseInt(r["upper95NS"], 10, 64)
		if e1 != nil || e2 != nil || e3 != nil || threshold < 0 {
			return nil, nil, fmt.Errorf("invalid comparison %v", id)
		}
		if fastest == "" || ref < best {
			fastest, best = engine, ref
		}
		saving := ""
		if verdict != "diagnostic" {
			n := requiredSaving(high, threshold)
			saving = number(n)
			needed = max(needed, n)
			if n > 0 {
				blockers = append(blockers, engine)
			}
		}

		var control projection
		if stages[0] != "" {
			var err error
			control, err = t.bound(key{op.fixture, op.name, c.metric, engine}, "")
			if err != nil {
				return nil, nil, err
			}
		}
		for _, stage := range stages {
			row := []string{a.host, a.run, series, op.fixture, op.name, engine, r["classification"], number(ref), r["lower95NS"], number(high), number(threshold), saving, stage}
			if stage == "" {
				row = append(row, "", "", "", "", "")
			} else {
				v := t.stats[key{op.fixture, op.name, stage, c.engine}].P50ns
				if v > duration {
					largest, duration = stage, v
				}
				residual, ok := residuals[stage]
				if !ok {
					var err error
					residual, err = t.bound(k, stage)
					if err != nil {
						return nil, nil, err
					}
					residuals[stage] = residual
				}
				projected, clears, err := residual.compare(control, threshold)
				if err != nil {
					return nil, nil, fmt.Errorf("%v vs %s: %w", id, engine, err)
				}
				if !clears {
					failed[stage] = true
				}
				row = append(row, projected...)
			}
			row = append(row, a.probes.columns(series == "views", op, adapterMetrics, engine)...)
			detail = append(detail, row)
		}
	}
	got, err := outcomes.verdict(card["group"] == "grid")
	if err != nil || got != verdict || len(refs) > 0 {
		return nil, nil, fmt.Errorf("inconsistent score %v", id)
	}

	required, scale := "", ""
	if verdict != "diagnostic" {
		required = number(needed)
	}
	if op.name == "remove" && series == "retained" {
		largest, scale = "retirement", card["p50NS"]
	} else if largest != "" {
		scale = number(duration)
		if op.name == "clean" {
			largest = "clean-" + largest
		} else if series == "retained" && largest == "layout" {
			largest = "flush"
		}
	}
	line = append(line, fastest, number(best), strings.Join(blockers, " "), required, largest, scale)

	parts, err := a.split.attribution(id, verdict, best)
	if err != nil {
		return nil, nil, err
	}
	line = append(line, parts...)
	line = append(line, omissions(verdict, stages, failed))
	line = append(line, a.probes.columns(series == "retained", op, workMetrics, "")...)
	return append(line, investigation(id, verdict, largest, parts)), detail, nil
}

func (p probes) columns(include bool, op operation, metrics []string, engine string) []string {
	result := make([]string, len(metrics))
	if include {
		for i, name := range metrics {
			result[i] = p.value(op, name, engine)
		}
	}
	return result
}

func (t timings) attribution(id rowID, verdict string, best int64) ([]string, error) {
	series, op := id.series, operation{id.fixture, id.operation}
	parts := []string{"", "", "", ""}
	if series == "retained" && op.name != "clean" && op.name != "remove" && verdict != "diagnostic" {
		apply := t.samples[key{op.fixture, op.name, "apply", logical.engine}]
		if len(apply) == 0 {
			return nil, fmt.Errorf("no split data %v", id)
		}
		values := make([]int64, 0, len(apply))
		for _, v := range apply {
			values = append(values, v)
		}
		m := median(values)
		parts = []string{number(m), strconv.FormatBool(m > best), number(t.stats[key{op.fixture, op.name, "delivery", logical.engine}].P50ns), number(t.stats[key{op.fixture, op.name, "afterDelivery", logical.engine}].P50ns)}
	}

	return parts, nil
}

func (residual projection) compare(control projection, threshold int64) ([]string, bool, error) {
	if len(residual.trials) != len(control.trials) || len(residual.trials) < 10 {
		return nil, false, fmt.Errorf("unpaired projection")
	}
	_, lo, hi := interval(residual.trials, control.trials)
	clears := hi < -threshold
	return []string{number(residual.p50), number(residual.p99), number(lo), number(hi), strconv.FormatBool(clears)}, clears, nil
}

// The split timings are independent of live and same-view measurements.
// They select a probe, never a deduction from a ranked time.
func investigation(id rowID, verdict, largest string, split []string) string {
	switch {
	case verdict == "diagnostic":
		return ""
	case id.operation == "clean":
		return "entry"
	case id.operation == "remove" || largest == "construct":
		return "lifetime"
	case id.series == "views":
		return "shared View and adapter"
	case id.series == "solve" || largest == "mutation":
		return largest
	case split[1] == "true":
		d, _ := strconv.ParseInt(split[2], 10, 64)
		after, _ := strconv.ParseInt(split[3], 10, 64)
		if after > d {
			return "scheduler and cleanup"
		}
		return "delivery"
	default:
		return "solve and handoff"
	}
}

// Group work by its next probe, putting budget misses and rows with
// viable single-stage bounds first. Preserve fixture order for ties.
func orderReview(summary [][]string) {
	cols := map[string]int{}
	for i, name := range summary[0] {
		cols[name] = i
	}
	priority := func(row []string) int {
		if row[cols["meetsBoth"]] == "false" {
			return 0
		}
		switch row[cols["classification"]] {
		case "diagnostic":
			return 5
		case "faster":
			return 4
		}
		switch row[cols["optimisticOmissions"]] {
		case "unmeasured":
			return 2
		case "insufficient":
			return 3
		default:
			return 1
		}
	}
	slices.SortStableFunc(summary[1:], func(a, b []string) int {
		if c := cmp.Compare(priority(a), priority(b)); c != 0 {
			return c
		}
		if c := strings.Compare(a[cols["investigate"]], b[cols["investigate"]]); c != 0 {
			return c
		}
		x, _ := strconv.ParseInt(a[cols["stageP50NS"]], 10, 64)
		y, _ := strconv.ParseInt(b[cols["stageP50NS"]], 10, 64)
		return cmp.Compare(y, x)
	})
}

// Each listed omission would clear every control in isolation. Avoid
// adding overlapping savings or counting an existing lead as a new one.
func omissions(verdict string, stages []string, failed map[string]bool) string {
	if verdict == "faster" || verdict == "diagnostic" {
		return ""
	}
	if stages[0] == "" {
		return "unmeasured"
	}
	var viable []string
	for _, stage := range stages {
		if !failed[stage] {
			viable = append(viable, stage)
		}
	}
	if len(viable) == 0 {
		return "insufficient"
	}
	return strings.Join(viable, " ")
}
