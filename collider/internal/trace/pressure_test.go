package trace

import "testing"

func TestHostCapacity(t *testing.T) {
	dir := t.TempDir()
	s := Sample(dir, dir)
	if s.MemoryTotalKB <= 0 || s.MemoryAvailableKB <= 0 || s.MemoryAvailableKB > s.MemoryTotalKB {
		t.Fatalf("invalid memory sample: %+v", s)
	}
	if s.CheckoutFreeKB <= 0 || s.CacheFreeKB <= 0 {
		t.Fatalf("missing disk sample: %+v", s)
	}
}
