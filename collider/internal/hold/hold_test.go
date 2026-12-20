package hold

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// settle is longer than a request that could go ahead waits to notice.
const settle = 250 * time.Millisecond

// take requests the machine from another goroutine. The first channel
// receives what it waits for, and the second its release once it holds.
func take(t *testing.T, set Set, work string, shared bool) (<-chan []Holder, <-chan func()) {
	t.Helper()
	busy, held := make(chan []Holder, 1), make(chan func(), 1)
	go func() {
		release, err := set.Take(t.Context(), Request{Resource: Machine, Shared: shared, Checkout: "/work/" + work, Work: work},
			func(holders []Holder) { busy <- holders })
		if err != nil {
			if !errors.Is(err, context.Canceled) {
				t.Error(err)
			}
			return
		}
		held <- release
	}()
	return busy, held
}

func receive[T any](t *testing.T, from <-chan T, what string) T {
	t.Helper()
	select {
	case value := <-from:
		return value
	case <-time.After(10 * time.Second):
		t.Fatalf("%s did not happen", what)
		panic("unreachable")
	}
}

func works(holders []Holder) string {
	var names []string
	for _, holder := range holders {
		names = append(names, holder.Work)
	}
	return strings.Join(names, " ")
}

// Builds share the machine. A measurement waits for those running, and no
// build that comes after it starts before it, so builds cannot hold it off.
func TestARequestToBeAloneHoldsOffLaterSharers(t *testing.T) {
	set := Set{root: t.TempDir()}
	_, first := take(t, set, "first", true)
	leaveFirst := receive(t, first, "the first build")
	_, second := take(t, set, "second", true)
	leaveSecond := receive(t, second, "a build beside the first")

	busy, measuring := take(t, set, "measurement", false)
	if got := works(receive(t, busy, "the measurement's wait")); got != "first second" {
		t.Errorf("the measurement waits for %q, want both builds", got)
	}
	busy, third := take(t, set, "third", true)
	if got := works(receive(t, busy, "the later build's wait")); got != "measurement" {
		t.Errorf("the later build waits for %q, want the measurement alone", got)
	}

	leaveFirst()
	select {
	case <-measuring:
		t.Fatal("the measurement shared the machine with a build")
	case <-third:
		t.Fatal("a later build passed the waiting measurement")
	case <-time.After(settle):
	}
	leaveSecond()
	leaveMeasurement := receive(t, measuring, "the measurement")
	select {
	case <-third:
		t.Fatal("a build shared the machine with a measurement")
	case <-time.After(settle):
	}
	leaveMeasurement()
	receive(t, third, "the later build")()

	holders, err := set.Holders()
	if err != nil || len(holders) != 0 {
		t.Errorf("after every release the set lists %v, %v", holders, err)
	}
}

// A cancelled request leaves the gate open for the others.
func TestACancelledRequestLeavesNothingHeld(t *testing.T) {
	set := Set{root: t.TempDir()}
	_, held := take(t, set, "build", true)
	release := receive(t, held, "the build")
	defer release()
	ctx, cancel := context.WithCancel(t.Context())
	_, err := set.Take(ctx, Request{Resource: Machine, Work: "measurement"}, func([]Holder) { cancel() })
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("the cancelled request ended with %v", err)
	}
	_, held = take(t, set, "next", true)
	receive(t, held, "a build after the cancelled request")()
	if holders, err := set.Holders(); err != nil || works(holders) != "build" {
		t.Errorf("the set lists %v, %v", holders, err)
	}
}

// A run that died cannot remove its record, so a reader does.
func TestTheRecordOfADeadRunIsDropped(t *testing.T) {
	set := Set{root: t.TempDir()}
	data, err := json.Marshal(Holder{Request: Request{Resource: Machine, Work: "dead"}})
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(set.root, "record-1"+holderSuffix)
	if err := os.WriteFile(path, data, 0600); err != nil {
		t.Fatal(err)
	}
	if holders, err := set.Holders(); err != nil || len(holders) != 0 {
		t.Errorf("the set lists %v, %v", holders, err)
	}
	if _, err := os.Stat(path); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("the dead run's record remains: %v", err)
	}
}

func TestWaitingNamesTheHolders(t *testing.T) {
	var holders []Holder
	for _, work := range []string{"a", "b", "c", "d", "e"} {
		holders = append(holders, Holder{Request: Request{Work: work, Checkout: "/work/tree"}, Since: time.Now()})
	}
	want := "waiting for the machine behind a in tree (for 0s), b in tree (for 0s), c in tree (for 0s), 2 more"
	if got := Waiting(Machine, holders); got != want {
		t.Errorf("got %q, want %q", got, want)
	}
	if got := Waiting("seat", nil); got != "waiting for the seat behind another run" {
		t.Errorf("with no holder listed, got %q", got)
	}
}
