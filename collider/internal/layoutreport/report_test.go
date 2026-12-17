package layoutreport

import (
	"slices"
	"testing"
)

func TestMatchedIntervalsPreserveTrialPairs(t *testing.T) {
	// Launch costs differ widely, but the paired difference is constant.
	a := []int64{10, 246, 781, 5, 34, 67, 22, 156, 43, 888}
	b := slices.Clone(a)
	for i := range b {
		b[i] += 4
	}
	for _, sign := range []int64{-1, 1} {
		delta, low, high := interval(a, b)
		if delta != 4*sign || low != delta || high != delta {
			t.Fatalf("lost pairing: %d [%d,%d]", delta, low, high)
		}
		a, b = b, a
	}
}
