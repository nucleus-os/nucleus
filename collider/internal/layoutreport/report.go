// Package layoutreport compares matched Swift and reference trials after
// measurement. Changes to the analysis do not invalidate raw observations.
package layoutreport

import (
	"bufio"
	"context"
	"encoding/csv"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"math/rand/v2"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"

	"github.com/nucleus-os/nucleus/collider/internal/identity"
	"github.com/nucleus-os/nucleus/collider/internal/task"
)

const targets = "integration-tests/layout/Reference/targets.csv"

// Report consumes the two independent measurement keys for one host.
func Report(owner string) task.Task {
	lanes := []string{"benchmark.aufbau-core." + owner, "benchmark.aufbau." + owner}
	return comparison(owner, "layout.report.", lanes, []string{"AufbauCore", "Aufbau"})
}

// Retained pairs the two storage designs within the same view workload.
func Retained(owner string) task.Task {
	return comparison(owner, "layout.retained.", []string{"benchmark.layout." + owner}, []string{"Retained"})
}

func comparison(owner, prefix string, lanes, engines []string) task.Task {
	outputs := []string{"comparisons"}
	if engines[0] == "Retained" {
		outputs = append(outputs, "scorecard")
	}
	return task.Task{
		Name: prefix + owner, Role: owner, Needs: lanes,
		Recipe: identity.Module + "/internal/layoutreport", Outputs: outputs,
		Inputs: func(ctx context.Context, env *task.Env) (identity.Inputs, error) {
			sources, err := identity.GitSources(ctx, env.Workspace, []string{targets})
			if err != nil {
				return identity.Inputs{}, err
			}
			inputs := identity.Inputs{Sources: sources, Consumed: map[string]string{}}
			for _, lane := range lanes {
				for _, slot := range []string{"summary", "samples"} {
					digest, err := env.Digest(lane, slot)
					if err != nil {
						return inputs, err
					}
					inputs.Consumed[lane+"."+slot] = digest
				}
			}
			return inputs, nil
		},
		Run: func(ctx context.Context, env *task.Env, dir string) (map[string]string, error) {
			budgets, limits, err := frozen(filepath.Join(env.Workspace, targets), owner)
			if err != nil {
				return nil, err
			}
			var report strings.Builder
			scores := make(scorecard)
			report.WriteString("host,fixture,operation,metric,engine,reference,n,trials,p50NS,p95NS,p99NS,maxNS,referenceP50NS,referenceP95NS,referenceP99NS,referenceMaxNS,pairedDeltaNS,lower95NS,upper95NS,thresholdNS,classification\n")
			for i, lane := range lanes {
				stats, err := env.Fetch(ctx, lane, "summary")
				if err != nil {
					return nil, err
				}
				samples, err := env.Fetch(ctx, lane, "samples")
				if err != nil {
					return nil, err
				}
				engine := engines[i]
				if err := compare(&report, owner, engine, stats, samples, budgets, scores); err != nil {
					return nil, fmt.Errorf("%s: %w", lane, err)
				}
			}
			paths := map[string]string{"comparisons": filepath.Join(dir, "comparisons.csv")}
			if engines[0] == "Retained" {
				path := filepath.Join(dir, "scorecard.csv")
				body, err := scores.csv(owner, limits)
				if err != nil {
					return nil, err
				}
				if err := os.WriteFile(path, body, 0644); err != nil {
					return nil, err
				}
				paths["scorecard"] = path
			}
			return paths, os.WriteFile(paths["comparisons"], []byte(report.String()), 0644)
		},
	}
}

type key struct{ fixture, operation, metric, engine string }

type distribution struct {
	Fixture, Operation, Metric, Engine                     string
	Count, LaunchesPerTrial                                int
	P50ns, P95ns, P99ns, MaxNS, MedianOfMediansNS, NoiseNS int64
	NoiseFraction                                          *float64
}

func frozen(path, owner string) (map[key]float64, map[operation]limit, error) {
	file, err := os.Open(path)
	if err != nil {
		return nil, nil, err
	}
	defer file.Close()
	rows, err := csv.NewReader(file).ReadAll()
	if err != nil {
		return nil, nil, err
	}
	budgets := map[key]float64{}
	limits := map[operation]limit{}
	for _, row := range rows {
		if row[0] != owner {
			continue
		}
		if (row[3] == "FlexView" || row[3] == "GridView") && row[4] == "native" {
			op := operation{row[1], row[2]}
			p50, err50 := strconv.ParseInt(row[8], 10, 64)
			p99, err99 := strconv.ParseInt(row[10], 10, 64)
			if _, seen := limits[op]; seen || err50 != nil || err99 != nil || p50 < 0 || p99 < p50 {
				return nil, nil, fmt.Errorf("invalid live budget %v", op)
			}
			limits[op] = limit{p50, p99}
		}
		if row[3] != "taffy-unrounded" {
			continue
		}
		fraction, err := strconv.ParseFloat(row[13], 64)
		if err != nil {
			return nil, nil, err
		}
		budgets[key{row[1], row[2], row[4], row[3]}] = fraction
	}
	if len(budgets) == 0 {
		return nil, nil, fmt.Errorf("no frozen targets for %s", owner)
	}
	return budgets, limits, nil
}

func median(values []int64) int64 {
	slices.Sort(values)
	lo, hi := values[(len(values)-1)/2], values[len(values)/2]
	return lo + (hi-lo)/2
}

// Resample matched trial differences, never the repeated edits within a
// process. Each cold trial summarizes an equal group of fresh launches.
func interval(candidate, reference []int64) (delta, low, high int64) {
	differences := make([]int64, len(candidate))
	for i := range differences {
		differences[i] = candidate[i] - reference[i]
	}
	rng := rand.New(rand.NewPCG(17, 96))
	sample := make([]int64, len(candidate))
	var estimates [5000]int64
	for i := range estimates {
		for j := range sample {
			sample[j] = differences[rng.IntN(len(differences))]
		}
		estimates[i] = median(sample)
	}
	slices.Sort(estimates[:])
	return median(differences), estimates[124], estimates[4874]
}

func compare(out io.Writer, host, engine, summary, samples string, budgets map[key]float64, scores scorecard) error {
	data, err := os.ReadFile(summary)
	if err != nil {
		return err
	}
	var results []distribution
	if err := json.Unmarshal(data, &results); err != nil {
		return err
	}
	stats := map[key]distribution{}
	for _, r := range results {
		if r.Metric == "native" || (engine != "Retained" && r.Metric == "solve") {
			stats[key{r.Fixture, r.Operation, r.Metric, r.Engine}] = r
		}
	}
	file, err := os.Open(samples)
	if err != nil {
		return err
	}
	defer file.Close()
	reader := csv.NewReader(bufio.NewReaderSize(file, 128*1024))
	reader.ReuseRecord = true
	reader.FieldsPerRecord = 10
	if _, err := reader.Read(); err != nil {
		return err
	}
	grouped := map[key][][]int64{}
	for {
		row, err := reader.Read()
		if err == io.EOF {
			break
		}
		if err != nil {
			return err
		}
		if row[7] == "true" || row[8] != "native" && (engine == "Retained" || row[8] != "solve") {
			continue
		}
		k := key{row[1], row[6], row[8], row[4]}
		launch, err := strconv.Atoi(row[2])
		if err != nil || launch < 0 || row[0] != host || stats[k].LaunchesPerTrial <= 0 {
			return fmt.Errorf("invalid trial %v", row)
		}
		index := launch / stats[k].LaunchesPerTrial
		ns, err := strconv.ParseInt(row[9], 10, 64)
		if err != nil || ns < 0 || index > len(grouped[k]) {
			return fmt.Errorf("invalid sample %v", row)
		}
		if index == len(grouped[k]) {
			grouped[k] = append(grouped[k], nil)
		}
		grouped[k][index] = append(grouped[k][index], ns)
	}
	trials := map[key][]int64{}
	for k, batches := range grouped {
		count := 0
		for _, batch := range batches {
			count += len(batch)
			trials[k] = append(trials[k], median(batch))
		}
		if count != stats[k].Count || len(batches) < 10 {
			return fmt.Errorf("incomplete series %v", k)
		}
	}
	seen := map[key]bool{}
	for _, ref := range results {
		if engine == "Retained" && ref.Metric != "native" {
			continue
		}
		if ref.Engine == engine || ref.Metric != "native" && ref.Metric != "solve" {
			continue
		}
		reference := key{ref.Fixture, ref.Operation, ref.Metric, ref.Engine}
		candidate := key{ref.Fixture, ref.Operation, ref.Metric, engine}
		r := stats[candidate]
		n := len(trials[candidate])
		if n == 0 || n != len(trials[reference]) || r.Count != ref.Count {
			return fmt.Errorf("unmatched trials %v / %v", candidate, reference)
		}
		seen[reference] = true
		delta, low, high := interval(trials[candidate], trials[reference])
		fraction := max(0.05, budgets[reference])
		if ref.NoiseFraction != nil {
			fraction = max(fraction, *ref.NoiseFraction)
		}
		if r.NoiseFraction != nil {
			fraction = max(fraction, *r.NoiseFraction)
		}
		threshold := int64(math.Ceil(fraction * float64(ref.MedianOfMediansNS)))
		if ref.NoiseFraction == nil || r.NoiseFraction == nil {
			threshold = max(threshold, r.NoiseNS, ref.NoiseNS)
		}
		classification := "unresolved"
		switch {
		case r.Count <= n:
			classification = "diagnostic"
		case low > threshold:
			classification = "slower"
		case high < -threshold:
			classification = "faster"
		}
		if engine == "Retained" && ref.Engine != "Separate" {
			if err := scores.add(r, ref.Engine, classification); err != nil {
				return err
			}
		}
		fmt.Fprintf(out, "%s,%s,%s,%s,%s,%s,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%s\n",
			host, r.Fixture, r.Operation, r.Metric, engine, ref.Engine, r.Count, n, r.P50ns, r.P95ns, r.P99ns, r.MaxNS,
			ref.P50ns, ref.P95ns, ref.P99ns, ref.MaxNS, delta, low, high, threshold, classification)
	}
	for k := range budgets {
		if engine == "Retained" && k.metric != "native" {
			continue
		}
		if !seen[k] {
			return fmt.Errorf("missing target %v", k)
		}
	}
	return nil
}
