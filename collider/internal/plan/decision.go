package plan

// situation is what a resolution knows of one task once its lookups and
// waits have ended.
type situation struct {
	// stored says the repository holds a verified product for the key.
	stored bool
	// handed says an earlier job of a run that cannot publish shared one.
	handed bool
	// elsewhere says another role or another job executes a miss.
	elsewhere bool
	// repeats says this resolution executes the task again to compare it
	// with its stored product.
	repeats bool
}

// decision is what a resolution does with one task.
type decision int

const (
	// execute runs the task here, or reuses what this account kept of it.
	execute decision = iota
	// useStored and useHanded take the product that exists.
	useStored
	useHanded
	// reportElsewhere leaves the task to whoever executes it, in a plan.
	reportElsewhere
	// Each refusal names what keeps the task without a product.
	refuseUncompared
	refuseFetchOnly
	refuseElsewhere
)

// decide applies the run's options to one task. It reads nothing else and
// changes nothing, so its rules hold whatever the lookups went through.
func (options Options) decide(task situation) decision {
	switch {
	case task.stored && !task.repeats:
		return useStored
	case task.handed && !task.stored:
		return useHanded
	case options.Reproduce && !task.stored && !(task.repeats && options.Await > 0):
		// Only beside the jobs that build what it repeats does a
		// reproduction execute a task before its product exists: it compares
		// once they publish it.
		return refuseUncompared
	case options.FetchOnly:
		return refuseFetchOnly
	case task.elsewhere && options.DryRun:
		return reportElsewhere
	case task.elsewhere:
		return refuseElsewhere
	}
	return execute
}

// declaredKeys reports whether this host's tasks keep the keys of the
// declared toolchains. Otherwise a host whose toolchains differ keys what
// it executes by its own.
func (options Options) declaredKeys() bool {
	return options.Publish || options.Reproduce || options.DeclaredKeys
}
