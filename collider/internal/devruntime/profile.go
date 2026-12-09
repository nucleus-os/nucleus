package devruntime

import (
	"encoding/csv"
	"fmt"
	"io"
	"maps"
	"math"
	"slices"
	"strconv"
	"strings"
)

// frameBudgets are the per-frame durations, in nanoseconds, a zone's
// overruns are counted against: 240, 360, and 500 Hz.
var frameBudgets = []struct {
	name        string
	nanoseconds int64
}{{"240hz", 4_166_667}, {"360hz", 2_777_778}, {"500hz", 2_000_000}}

// Summary condenses a capture's exported zones and plots.
type Summary struct {
	// Zones counts each named zone's occurrences.
	Zones map[string]int
	// Overruns counts, per zone and budget, the occurrences longer than
	// the budget.
	Overruns map[string]map[string]int
	// Plots summarizes each numeric plot.
	Plots map[string]Plot
}

// Plot is a numeric plot's distribution.
type Plot struct {
	Count              int
	P50, P90, P99, Max float64
}

// Summarize reads tracy-csvexport's zone export (name, src_file,
// src_line, ns_since_start, exec_time_ns, ...) and plot export (name, ...,
// with the value in the seventh column).
func Summarize(zones, plots io.Reader) (Summary, error) {
	summary := Summary{Zones: map[string]int{}, Overruns: map[string]map[string]int{}, Plots: map[string]Plot{}}
	if err := rows(zones, func(fields []string) {
		name := fields[0]
		if name == "" {
			return
		}
		summary.Zones[name]++
		if len(fields) < 5 {
			return
		}
		duration, err := strconv.ParseInt(fields[4], 10, 64)
		if err != nil {
			return
		}
		for _, budget := range frameBudgets {
			if duration > budget.nanoseconds {
				if summary.Overruns[name] == nil {
					summary.Overruns[name] = map[string]int{}
				}
				summary.Overruns[name][budget.name]++
			}
		}
	}); err != nil {
		return Summary{}, fmt.Errorf("read the zone export: %w", err)
	}
	samples := map[string][]float64{}
	if err := rows(plots, func(fields []string) {
		if len(fields) < 7 {
			return
		}
		value, err := strconv.ParseFloat(fields[6], 64)
		if err == nil && !math.IsInf(value, 0) && !math.IsNaN(value) {
			samples[fields[0]] = append(samples[fields[0]], value)
		}
	}); err != nil {
		return Summary{}, fmt.Errorf("read the plot export: %w", err)
	}
	for name, values := range samples {
		slices.Sort(values)
		percentile := func(fraction float64) float64 {
			return values[max(1, int(math.Ceil(fraction*float64(len(values)))))-1]
		}
		summary.Plots[name] = Plot{len(values), percentile(0.5), percentile(0.9), percentile(0.99), values[len(values)-1]}
	}
	return summary, nil
}

// Empty reports a capture with neither zones nor plots: the compositor
// failed before it profiled anything.
func (s Summary) Empty() bool { return len(s.Zones) == 0 && len(s.Plots) == 0 }

// String renders the summary as sorted key=value lines.
func (s Summary) String() string {
	var lines []string
	for _, name := range slices.Sorted(maps.Keys(s.Zones)) {
		lines = append(lines, fmt.Sprintf("%s=%d", name, s.Zones[name]))
	}
	for _, name := range slices.Sorted(maps.Keys(s.Plots)) {
		p := s.Plots[name]
		lines = append(lines, fmt.Sprintf("%s.count=%d", name, p.Count))
		for _, v := range []struct {
			key   string
			value float64
		}{{"p50", p.P50}, {"p90", p.P90}, {"p99", p.P99}, {"max", p.Max}} {
			lines = append(lines, fmt.Sprintf("%s.%s=%s", name, v.key, strconv.FormatFloat(v.value, 'g', -1, 64)))
		}
	}
	for _, name := range slices.Sorted(maps.Keys(s.Overruns)) {
		for _, budget := range frameBudgets {
			if count := s.Overruns[name][budget.name]; count > 0 {
				lines = append(lines, fmt.Sprintf("%s.over_%s=%d", name, budget.name, count))
			}
		}
	}
	return strings.Join(lines, "\n") + "\n"
}

// rows calls row for every record after the header.
func rows(input io.Reader, row func([]string)) error {
	reader := csv.NewReader(input)
	reader.FieldsPerRecord = -1
	if _, err := reader.Read(); err == io.EOF {
		return nil
	} else if err != nil {
		return err
	}
	for {
		fields, err := reader.Read()
		if err == io.EOF {
			return nil
		}
		if err != nil {
			return err
		}
		row(fields)
	}
}

// SessionStatus is the supervisor's status file: key=value lines naming the
// latest milestone, the role that reached it, and a failure's reason.
func SessionStatus(text string) (milestone, role, reason string) {
	for _, line := range strings.Split(text, "\n") {
		key, value, ok := strings.Cut(line, "=")
		if !ok {
			continue
		}
		switch key {
		case "milestone":
			milestone = value
		case "role":
			role = value
		case "reason":
			reason = value
		}
	}
	return milestone, role, reason
}
