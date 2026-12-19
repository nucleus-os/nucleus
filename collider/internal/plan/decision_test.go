package plan

import (
	"testing"
	"time"
)

// Every combination of options and facts keeps the rules a product's trust
// rests on.
func TestEveryDecisionKeepsItsRules(t *testing.T) {
	const facts = 9
	for bits := range 1 << facts {
		is := func(bit int) bool { return bits>>bit&1 == 1 }
		options := Options{Publish: is(0), Reproduce: is(1), FetchOnly: is(2), DryRun: is(3)}
		if is(4) {
			options.Await = time.Minute
		}
		task := situation{stored: is(5), handed: is(6), elsewhere: is(7), repeats: is(8)}
		if task.repeats && (!options.Reproduce || task.elsewhere) {
			// Only a reproduction repeats, and only what this host owns.
			continue
		}
		held := task.stored || task.handed
		got := options.decide(task)
		rule := func(holds bool, text string) {
			if !holds {
				t.Errorf("%+v with publish %t, reproduce %t, fetch-only %t, dry run %t, await %s: decision %d breaks: %s",
					task, options.Publish, options.Reproduce, options.FetchOnly, options.DryRun, options.Await, got, text)
			}
		}
		rule((got == useStored) == (task.stored && !task.repeats), "a stored product is used exactly when nothing repeats it")
		rule((got == useHanded) == (task.handed && !task.stored), "a run's own artifact is used only where the store has no product")
		rule(got != execute || !task.elsewhere, "a task another role or job owns never executes here")
		rule(got != execute || !options.FetchOnly, "a fetch-only run never executes")
		rule(got != execute || !options.Reproduce || task.repeats, "a reproduction executes only what it repeats")
		rule(got != execute || !options.Reproduce || task.stored || options.Await > 0, "a reproduction executes only what it can compare")
		rule(got != reportElsewhere || options.DryRun && !held, "only a plan leaves a task without a product")
		rule(got < refuseUncompared || !held || task.repeats, "a task whose product exists is refused only as a repetition")
		rule(got < refuseUncompared || options.Reproduce || options.FetchOnly || !options.DryRun, "a plan refuses nothing")
	}
}
