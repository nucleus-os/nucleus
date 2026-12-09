# CI diagnostic artifacts

## Invariant

Every build job uploads its Collider run records to its GitHub Actions run,
whatever its outcome, cancellation included. A hosted runner is discarded
after its job, so those records and the job's own log are the run's whole
evidence.

## Contents

The job's `.nucleus/runs` directory uploads as `collider-runs-<job>`, where
`<job>` is the name `collider ci jobs` gave it, and GitHub keeps it for
fourteen days under the repository's Actions access controls. Each run record
holds the run's plan, its result summary, and every task's log. A run that
was interrupted has no summary, and `collider runs` reports it interrupted.

Crashes are recorded in the logs that already exist:

- a Collider crash prints every goroutine's stack to the job log;
- a compiler crash prints its stack dump into the task's log;
- a Linux test lane names the Swift backtracer, so a crashing test prints the
  crashed thread's backtrace into its log.

The job summary lists each failure with the end of its log, and compiler
errors become annotations on the changed files.

## Boundaries

Credentials reach Collider only through its environment and are never written
into commands or logs, so run records need no scrubbing. A runner that is
terminated before the upload step runs leaves only GitHub's own job log; the
absence of a record is never evidence that a task passed.
