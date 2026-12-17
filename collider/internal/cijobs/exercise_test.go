package cijobs

import "testing"

// A seeded failure for the hosted availability exercise: an enabled check
// that fails is recorded beside the suspension in force. This test lives on
// the exercise's pull request only and is never merged.
func TestSeededFailureForTheAvailabilityExercise(t *testing.T) {
	t.Fatal("seeded failure: an enabled check fails while the macOS role is suspended")
}
