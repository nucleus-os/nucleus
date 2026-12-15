package trace

import (
	"cmp"
	"slices"
	"time"
)

// Exchanges joins completed cross-job waits, including work off the
// critical path. The consumer may have queued before publication, so
// its queue time describes the entire wait, not just the final delay.
type Exchanges struct {
	Samples    []Exchange `json:"samples,omitempty"`
	Missing    int        `json:"missing"`
	Ambiguous  int        `json:"ambiguous"`
	Late       int        `json:"late"`
	Inversions int        `json:"inversions"`
	Median     *float64   `json:"medianSeconds,omitempty"`
	P95        *float64   `json:"p95Seconds,omitempty"`
}

type Exchange struct {
	Handoff
	Queue     float64 `json:"queueSeconds"`
	Transport float64 `json:"transportSeconds"`
	Wait      float64 `json:"waitSeconds"`
	Requests  int     `json:"requests"`
}

func exchanges(runs []indexed) *Exchanges {
	type key struct{ attempt, task, digest string }
	type publication struct {
		producer string
		at       time.Time
	}
	products := map[key][]publication{}
	for _, r := range runs {
		h := r.run.Header
		if h.Attempt == "" {
			continue
		}
		for name, event := range r.settled {
			if event.Result.State != "executed" || event.Result.Key == "" {
				continue
			}
			for _, s := range r.spans[name] {
				if s.Span == SpanPublish && s.Outcome == "" {
					k := key{h.Attempt, name, event.Result.Key}
					products[k] = append(products[k], publication{h.ID, r.wall(s.At)})
				}
			}
		}
	}
	var result Exchanges
	for _, r := range runs {
		h := r.run.Header
		if h.Attempt == "" {
			continue
		}
		for name, event := range r.settled {
			if event.Result.State != "hit" {
				continue
			}
			for _, s := range r.spans[name] {
				if s.Span != SpanAwait || s.Outcome != "" {
					continue
				}
				matches := products[key{h.Attempt, name, event.Result.Key}]
				if len(matches) == 0 {
					result.Missing++
					continue
				}
				if len(matches) > 1 {
					result.Ambiguous++
					continue
				}
				p := matches[0]
				if r.wall(s.Start).After(p.at) {
					result.Late++
				}
				delay := r.wall(s.At).Sub(p.at)
				if delay < 0 {
					result.Inversions++
					continue
				}
				result.Samples = append(result.Samples, Exchange{
					Handoff: Handoff{Task: name, Key: event.Result.Key, Producer: p.producer, Consumer: h.ID, Seconds: delay.Seconds()},
					Queue:   seconds(s.DispatchWait), Transport: seconds(s.Transport), Wait: seconds(s.At - s.Start), Requests: s.Requests,
				})
			}
		}
	}
	n := len(result.Samples)
	if n+result.Missing+result.Ambiguous+result.Inversions == 0 {
		return nil
	}
	slices.SortFunc(result.Samples, func(a, b Exchange) int {
		return cmp.Or(cmp.Compare(a.Seconds, b.Seconds), cmp.Compare(a.Consumer, b.Consumer), cmp.Compare(a.Task, b.Task))
	})
	if n > 0 {
		median := (result.Samples[n/2].Seconds + result.Samples[(n-1)/2].Seconds) / 2
		result.Median = &median
	}
	if n >= TailSamples {
		result.P95 = &result.Samples[95*(n-1)/100].Seconds
	}
	return &result
}
