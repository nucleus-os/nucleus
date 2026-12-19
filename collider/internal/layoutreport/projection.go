package layoutreport

import (
	"bufio"
	"encoding/csv"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"slices"
	"strconv"
)

// Keep sample identity until the subtraction. Independent distributions
// (including the split driver's delivery times) cannot be deducted.
type observation struct{ launch, step int }
type observations map[observation]int64
type timings struct {
	stats   map[key]distribution
	samples map[key]observations
}

func readTimings(host, summary, path string, c comparison) (timings, error) {
	t := timings{map[key]distribution{}, map[key]observations{}}
	b, err := os.ReadFile(summary)
	if err != nil {
		return t, err
	}
	var ds []distribution
	if err := json.Unmarshal(b, &ds); err != nil {
		return t, err
	}
	for _, d := range ds {
		k := key{d.Fixture, d.Operation, d.Metric, d.Engine}
		if _, ok := t.stats[k]; ok || d.LaunchesPerTrial <= 0 || d.Count <= 0 {
			return t, fmt.Errorf("invalid distribution %v", k)
		}
		t.stats[k] = d
	}
	f, err := os.Open(path)
	if err != nil {
		return t, err
	}
	defer f.Close()
	r := csv.NewReader(bufio.NewReaderSize(f, 128*1024))
	r.FieldsPerRecord = 10
	r.ReuseRecord = true
	if _, err = r.Read(); err != nil {
		return t, err
	}
	for {
		row, err := r.Read()
		if err == io.EOF {
			break
		}
		if err != nil {
			return t, err
		}
		if row[7] == "true" || row[8] != c.metric && (row[4] != c.engine || !slices.Contains([]string{"layout", "mutation", "construct", "apply"}, row[8])) {
			continue
		}
		k := key{row[1], row[6], row[8], row[4]}
		launch, e1 := strconv.Atoi(row[2])
		step, e2 := strconv.Atoi(row[5])
		ns, e3 := strconv.ParseInt(row[9], 10, 64)
		id := observation{launch, step}
		if _, dup := t.samples[k][id]; dup || e1 != nil || e2 != nil || e3 != nil || ns < 0 || launch < 0 || step < 0 || row[0] != host || row[7] != "false" || t.stats[k].Count == 0 {
			return t, fmt.Errorf("invalid timing %v", row)
		}
		if t.samples[k] == nil {
			t.samples[k] = observations{}
		}
		t.samples[k][id] = ns
	}
	for k, s := range t.samples {
		if t.stats[k].Count != len(s) {
			return t, fmt.Errorf("incomplete observations for %v", k)
		}
	}
	return t, nil
}

type projection struct {
	p50, p99 int64
	trials   []int64
}

// Each bound removes one entire interval, including mandatory work.
// Compute trial medians before pairing and percentiles over all samples.
func project(total, part observations, launches int) (projection, error) {
	if launches <= 0 || len(total) == 0 || part != nil && len(part) != len(total) {
		return projection{}, fmt.Errorf("unmatched interval")
	}
	var values []int64
	batches := map[int][]int64{}
	for id, v := range total {
		if part != nil {
			n, ok := part[id]
			if !ok || n < 0 || n > v {
				return projection{}, fmt.Errorf("invalid deduction at %v", id)
			}
			v -= n
		}
		values = append(values, v)
		i := id.launch / launches
		batches[i] = append(batches[i], v)
	}
	slices.Sort(values)
	p := projection{p50: values[(len(values)-1)/2], p99: values[(len(values)*99+99)/100-1]}
	for i := range len(batches) {
		if len(batches[i]) == 0 {
			return projection{}, fmt.Errorf("missing trial %d", i)
		}
		p.trials = append(p.trials, median(batches[i]))
	}
	return p, nil
}

func (t timings) bound(k key, phase string) (projection, error) {
	var part observations
	if phase != "" {
		pk := k
		pk.metric = phase
		part = t.samples[pk]
		if part == nil {
			return projection{}, fmt.Errorf("missing phase %v", pk)
		}
	}
	return project(t.samples[k], part, t.stats[k].LaunchesPerTrial)
}
