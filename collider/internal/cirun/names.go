package cirun

import "strings"

// The jobs of the hosted workflows are named for the system they run on and
// what they do there. One name serves GitHub's job list, the job's artifacts
// and registry share, the waits of other jobs and the gates of a release, so
// each is made here.
//
// GitHub gives a matrix job this form by itself, from its workflow job and
// its matrix value, when the workflow writes no name for it. A name written
// as an expression over the matrix would show as that expression whenever
// the job is skipped, because a skipped job has no matrix value.

// Named is the name of a workflow's job, or of the part of it a matrix value
// names.
func Named(job, part string) string {
	if part == "" {
		return job
	}
	return job + " (" + part + ")"
}

// System is the operating system of a role.
func System(host string) string {
	system, _, _ := strings.Cut(host, "-")
	return system
}

// CheckJob names what tests Collider on a role. The Mac's one job does so in
// a step, and Conclusions reports the step by this name.
func CheckJob(host string) string { return Named(System(host), "collider tests") }

// checkStep is the step that tests Collider, in whichever job does.
const checkStep = "Test Collider and its launcher"
