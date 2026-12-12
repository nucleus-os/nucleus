package trace

import (
	"fmt"
	"io"
	"slices"
	"strings"
	"text/tabwriter"
)

// TailSamples is how many trials a tail estimate needs: with fewer, the
// largest value is one observation and no estimate of a percentile.
const TailSamples = 20

// Measure is one quantity across repeated trials of the same work.
type Measure struct {
	Name string `json:"name"`
	// Unit is seconds, bytes, or count.
	Unit   string    `json:"unit"`
	Values []float64 `json:"values"`
	Median float64   `json:"median"`
	Min    float64   `json:"min"`
	Max    float64   `json:"max"`
	// P95 is reported from TailSamples trials on.
	P95 *float64 `json:"p95,omitempty"`
}

// Trials compares runs that repeated one selection under one condition:
// how many there were, and each measure's median and spread.
type Trials struct {
	Runs     []RunSummary `json:"runs"`
	Measures []Measure    `json:"measures"`
	// Differs lists what the trials did not repeat: a different revision,
	// host, or count of tasks in a state, which makes them poor samples of
	// one condition.
	Differs []string `json:"differs,omitempty"`
}

// Repeated summarizes each run on its own and compares them as trials.
func Repeated(runs []Run) Trials {
	trials := Trials{}
	values := map[string][]float64{}
	units := map[string]string{}
	var names []string
	record := func(index int, name, unit string, value float64) {
		if _, ok := values[name]; !ok {
			values[name] = make([]float64, len(runs))
			units[name] = unit
			names = append(names, name)
		}
		values[name][index] = value
	}
	var first Summary
	for index, run := range runs {
		summary := Summarize([]Run{run})
		trials.Runs = append(trials.Runs, summary.Runs[0])
		record(index, "wall", "seconds", summary.WallSeconds)
		record(index, "critical path", "seconds", summary.CriticalSeconds)
		record(index, "executed, reusable", "seconds", summary.ReusableSeconds)
		for _, span := range sortedKeys(summary.Spans) {
			total := summary.Spans[span]
			record(index, span, "seconds", total.Seconds)
			if total.Bytes > 0 {
				record(index, span+" bytes", "bytes", float64(total.Bytes))
			}
		}
		for _, class := range sortedKeys(summary.Actions) {
			record(index, "action: "+class, "seconds", summary.Actions[class].Seconds)
			record(index, "action: "+class+" CPU", "seconds", summary.Actions[class].CPUSeconds)
		}
		for _, state := range sortedKeys(summary.Tasks) {
			record(index, "tasks "+state, "count", float64(summary.Tasks[state]))
		}
		record(index, "peak load", "count", summary.Runs[0].PeakLoad)
		if index == 0 {
			first = summary
			continue
		}
		if a, b := first.Runs[0], summary.Runs[0]; a.Host != b.Host || a.Revision != b.Revision {
			trials.Differs = append(trials.Differs, fmt.Sprintf("%s ran %s on %s; %s ran %s on %s", a.ID, a.Revision, a.Host, b.ID, b.Revision, b.Host))
		}
		if !equalCounts(first.Tasks, summary.Tasks) {
			trials.Differs = append(trials.Differs, fmt.Sprintf("%s settled %s; %s settled %s",
				first.Runs[0].ID, counts(first.Tasks), summary.Runs[0].ID, counts(summary.Tasks)))
		}
	}
	for _, name := range names {
		measure := Measure{Name: name, Unit: units[name], Values: values[name]}
		sorted := slices.Sorted(slices.Values(measure.Values))
		measure.Min, measure.Max = sorted[0], sorted[len(sorted)-1]
		middle := len(sorted) / 2
		measure.Median = sorted[middle]
		if len(sorted)%2 == 0 {
			measure.Median = (sorted[middle-1] + sorted[middle]) / 2
		}
		if len(sorted) >= TailSamples {
			// Nearest rank.
			p95 := sorted[(len(sorted)*95+99)/100-1]
			measure.P95 = &p95
		}
		trials.Measures = append(trials.Measures, measure)
	}
	return trials
}

func equalCounts(a, b map[string]int) bool {
	if len(a) != len(b) {
		return false
	}
	for name, count := range a {
		if b[name] != count {
			return false
		}
	}
	return true
}

func counts(tasks map[string]int) string {
	var parts []string
	for _, state := range sortedKeys(tasks) {
		parts = append(parts, fmt.Sprintf("%d %s", tasks[state], state))
	}
	return strings.Join(parts, ", ")
}

// Write prints the comparison.
func (trials Trials) Write(output io.Writer) error {
	fmt.Fprintf(output, "%d trials\n", len(trials.Runs))
	for _, difference := range trials.Differs {
		fmt.Fprintf(output, "not one condition: %s\n", difference)
	}
	table := tabwriter.NewWriter(output, 0, 4, 2, ' ', 0)
	fmt.Fprintln(table, "MEASURE\tMEDIAN\tMIN\tMAX\tSPREAD\tP95")
	for _, measure := range trials.Measures {
		format := func(value float64) string {
			switch measure.Unit {
			case "seconds":
				return duration(value)
			case "bytes":
				return fmt.Sprintf("%.1f MiB", value/(1<<20))
			}
			return fmt.Sprintf("%g", value)
		}
		spread, tail := "", ""
		if measure.Median > 0 {
			spread = fmt.Sprintf("%.0f%%", 100*(measure.Max-measure.Min)/measure.Median)
		}
		if measure.P95 != nil {
			tail = format(*measure.P95)
		}
		fmt.Fprintf(table, "%s\t%s\t%s\t%s\t%s\t%s\n", measure.Name, format(measure.Median), format(measure.Min), format(measure.Max), spread, tail)
	}
	return table.Flush()
}
