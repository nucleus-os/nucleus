package actionstrace

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"net/url"
	"path"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/trace"
)

// A lane comparison reads several attempts. Each attempt's records are read
// under the limits of one attempt's report, reduced to what they settled, and
// dropped: a reading holds no trace past its own run.

var branchURL = regexp.MustCompile(`^https://github\.com/([a-zA-Z0-9_-]+/[a-zA-Z0-9_-][a-zA-Z0-9_.-]*)/tree/([a-zA-Z0-9_][a-zA-Z0-9_./-]*)$`)

// maxPlan bounds one record's map from its actions to their logs.
const maxPlan = 8 << 20

// AttemptRead is one attempt a comparison read.
type AttemptRead struct {
	Repository string `json:"repository"`
	Run        int64  `json:"run"`
	Attempt    int    `json:"attempt"`
	// Domain is the trust domain GitHub's own description of the run places
	// it in: a branch of the repository, or a pull request's head.
	Domain   string `json:"domain"`
	Revision string `json:"revision"`
	// Records counts the attempt's run records read.
	Records int `json:"records"`
}

// Unavailable is evidence a comparison asked for and could not read. It is
// never a pass.
type Unavailable struct {
	Run     int64  `json:"run"`
	Attempt int    `json:"attempt,omitempty"`
	Job     string `json:"job,omitempty"`
	JobID   int64  `json:"jobID,omitempty"`
	Reason  string `json:"reason"`
}

// Window is the stretch of a branch's retained runs a comparison covered.
type Window struct {
	Repository string    `json:"repository"`
	Branch     string    `json:"branch"`
	Since      time.Time `json:"since"`
	// Runs counts the branch's runs created in the window. Passed passed in
	// their only attempt and Clean ended with no failed job: neither holds a
	// failed lane, and neither is read. Read had a failed job, whose records
	// were read from every attempt.
	Runs   int `json:"runs"`
	Passed int `json:"passed"`
	Clean  int `json:"clean"`
	Read   int `json:"read"`
	// Unread were left once the reading had made the requests Budget gives
	// the branch's runs, and Truncated says GitHub listed no further back
	// than the oldest run here.
	Unread    int  `json:"unread"`
	Truncated bool `json:"truncated,omitempty"`
	Requests  int  `json:"requests"`
	Budget    int  `json:"budget,omitempty"`
}

// History is what the attempts a comparison read hold about their lanes.
type History struct {
	Observed    []trace.Observed `json:"-"`
	Attempts    []AttemptRead    `json:"attempts"`
	Unavailable []Unavailable    `json:"unavailable,omitempty"`
	Window      *Window          `json:"window,omitempty"`
}

// Reader reads attempts for a lane comparison. It holds no product-store
// credential and decides nothing about a build.
type Reader struct {
	// Budget bounds the requests a reading of a branch makes; zero is no
	// bound. The branch's own runs take five sixths of it, oldest left
	// unread, and the runs the product store names take the rest.
	Budget  int
	History History

	client *http.Client
	token  string
	api    string
	// asking guards what several questions asked at once all touch: the
	// request count and what GitHub listed of each run.
	asking   sync.Mutex
	requests int
	jobs     map[string][]jobInfo
	listed   map[string][]*held
	// attempts places each attempt read in History, and taken says how each
	// archive already asked for ended, so none is asked for twice.
	attempts map[string]int
	taken    map[string]string
	// recording names the jobs GitHub lists run records for, and unrecorded
	// the failed jobs with none that settle has yet to place.
	recording  map[string]bool
	unrecorded []Unavailable
}

// spent says the reading opens no further run: it has made its budget of
// requests, or all but what it keeps for the runs the product store names.
// pending counts the requests of runs it has chosen to open and not yet
// asked about.
func (reader *Reader) spent(keeping bool, pending int) bool {
	limit := reader.Budget
	if keeping {
		limit -= reader.Budget / 6
	}
	return reader.Budget > 0 && reader.requests+pending >= limit
}

// together is how many runs a branch reading asks GitHub about at once.
// GitHub takes a second or more to list a run's jobs, so a reading that
// asked in turn would spend nearly all of its time waiting for listings.
const together = 8

// ahead asks count independent questions at once and returns what failed.
func ahead(count int, ask func(index int) error) error {
	failures := make([]error, count)
	var asking sync.WaitGroup
	for index := range count {
		asking.Go(func() { failures[index] = ask(index) })
	}
	asking.Wait()
	return errors.Join(failures...)
}

// web is where GitHub shows a person what its API describes.
const web = "https://github.com/"

// NewReader prepares a reading that presents token to GitHub, or an existing
// gh login when token is empty.
func NewReader(ctx context.Context, token string) *Reader {
	return &Reader{client: newClient(), token: credential(ctx, token), api: "https://api.github.com/"}
}

type runInfo struct {
	ID         int64     `json:"id"`
	Number     int       `json:"run_attempt"`
	Event      string    `json:"event"`
	Branch     string    `json:"head_branch"`
	Revision   string    `json:"head_sha"`
	Conclusion string    `json:"conclusion"`
	Created    time.Time `json:"created_at"`
	Head       *struct {
		Name string `json:"full_name"`
	} `json:"head_repository"`
}

type jobInfo struct {
	ID         int64  `json:"id"`
	Name       string `json:"name"`
	Conclusion string `json:"conclusion"`
	URL        string `json:"html_url"`
}

// domain places a run by what GitHub says of it, never by what its records
// claim: a branch of the repository itself, or a pull request's head, whose
// code and records the repository does not vouch for.
func (info runInfo) domain(repository string) string {
	head := ""
	if info.Head != nil {
		head = info.Head.Name
	}
	if strings.HasPrefix(info.Event, "pull_request") || !strings.EqualFold(head, repository) {
		return "pull request " + head + ":" + info.Branch
	}
	return repository + "@" + info.Branch
}

func (reader *Reader) source(repository string) source {
	return source{reader.client, reader.api + "repos/" + repository + "/actions/", reader.token}
}

func (reader *Reader) get(ctx context.Context, repository, suffix string, limit int64) ([]byte, error) {
	reader.asking.Lock()
	reader.requests++
	reader.asking.Unlock()
	return reader.source(repository).get(ctx, suffix, limit)
}

// ReadRun reads the attempts a run address selects: the one it names, or
// every attempt of the run.
func (reader *Reader) ReadRun(ctx context.Context, address string) error {
	parts := runURL.FindStringSubmatch(address)
	if parts == nil {
		return fmt.Errorf("expected https://github.com/OWNER/REPO/actions/runs/ID with optional /attempts/N")
	}
	only := 0
	if parts[3] != "" {
		fmt.Sscan(parts[3], &only)
	}
	defer reader.settle()
	return reader.readAddressed(ctx, parts[1], parts[2], only)
}

// readAddressed reads a run known by its number alone.
func (reader *Reader) readAddressed(ctx context.Context, repository, id string, only int) error {
	data, err := reader.get(ctx, repository, "runs/"+id, 4<<20)
	if err != nil {
		return err
	}
	var info runInfo
	if json.Unmarshal(data, &info) != nil || info.Number < 1 || fmt.Sprint(info.ID) != id || only > info.Number {
		return fmt.Errorf("unexpected workflow run or attempt")
	}
	return reader.readRun(ctx, repository, info, only, nil)
}

// settle lists the failed jobs that left no run record, once the reading
// knows which jobs leave one: a job whose name has records elsewhere among
// the runs read. A failed job that records nothing by design holds no lane,
// and its silence is no missing evidence.
func (reader *Reader) settle() {
	var waiting []Unavailable
	for _, entry := range reader.unrecorded {
		if reader.recording[entry.Job] {
			reader.History.Unavailable = append(reader.History.Unavailable, entry)
		} else {
			waiting = append(waiting, entry)
		}
	}
	reader.unrecorded = waiting
	if reader.History.Window != nil {
		reader.History.Window.Requests = reader.requests
	}
}

// listJobs asks GitHub for the jobs of one attempt, once in a reading.
func (reader *Reader) listJobs(ctx context.Context, repository, id string, attempt int) ([]jobInfo, error) {
	name := fmt.Sprintf("%s/%s/%d", repository, id, attempt)
	reader.asking.Lock()
	jobs, ok := reader.jobs[name]
	reader.asking.Unlock()
	if ok {
		return jobs, nil
	}
	for page := 1; ; page++ {
		if page > 10 {
			return nil, fmt.Errorf("too many jobs")
		}
		data, err := reader.get(ctx, repository, fmt.Sprintf("runs/%s/attempts/%d/jobs?per_page=100&page=%d", id, attempt, page), 16<<20)
		if err != nil {
			return nil, err
		}
		var response struct{ Jobs []jobInfo }
		if err := json.Unmarshal(data, &response); err != nil {
			return nil, err
		}
		jobs = append(jobs, response.Jobs...)
		if len(response.Jobs) < 100 {
			break
		}
	}
	reader.asking.Lock()
	defer reader.asking.Unlock()
	if reader.jobs == nil {
		reader.jobs = map[string][]jobInfo{}
	}
	reader.jobs[name] = jobs
	return jobs, nil
}

// listRecords asks GitHub for the run records it lists for one run, those
// of every attempt, once in a reading.
func (reader *Reader) listRecords(ctx context.Context, repository, id string) ([]*held, error) {
	name := repository + "/" + id
	reader.asking.Lock()
	records, ok := reader.listed[name]
	reader.asking.Unlock()
	if ok {
		return records, nil
	}
	for page := 1; ; page++ {
		if page > 10 {
			return nil, fmt.Errorf("too many run artifacts")
		}
		data, err := reader.get(ctx, repository, fmt.Sprintf("runs/%s/artifacts?per_page=100&page=%d", id, page), 4<<20)
		if err != nil {
			return nil, err
		}
		var listing struct{ Artifacts []*held }
		if err := json.Unmarshal(data, &listing); err != nil {
			return nil, err
		}
		for _, artifact := range listing.Artifacts {
			if job, ok := strings.CutPrefix(artifact.Name, "collider-runs-"); ok {
				artifact.job = job
				records = append(records, artifact)
			}
		}
		if len(listing.Artifacts) < 100 {
			break
		}
	}
	reader.asking.Lock()
	defer reader.asking.Unlock()
	if reader.listed == nil {
		reader.listed = map[string][]*held{}
	}
	reader.listed[name] = records
	return records, nil
}

// failed says a job ran to a failure of its own. A cancelled job reported
// none.
func (job jobInfo) failed() bool {
	return job.Conclusion == "failure" || job.Conclusion == "timed_out"
}

// held is one artifact GitHub lists for a run.
type held struct {
	ID      int64  `json:"id"`
	Name    string `json:"name"`
	Digest  string `json:"digest"`
	Expired bool   `json:"expired"`
	Size    int64  `json:"size_in_bytes"`

	job  string
	data []byte
	err  error
}

// How an archive that was asked for ended.
const (
	takenRead       = "read"
	takenUnreadable = "unreadable"
)

// reading is one run being read: the attempts it selects, the archives it
// takes, and what its jobs turn out to have left.
type reading struct {
	repository string
	info       runInfo
	only       int
	jobs       map[int][]jobInfo
	// fresh are the attempts this reading is the first to open: what their
	// failed jobs left is accounted once.
	fresh    []int
	archives []*held
	recorded map[int]map[string]bool
	// expired and unreadable name the jobs whose records GitHub lists and
	// the reading could not take, and emptied those whose records it took.
	expired, unreadable, emptied map[string]bool
	seen                         map[string]bool
	// remaining bounds what the run's traces expand to.
	remaining int64
}

func (run *reading) selected(attempt int) bool {
	return attempt >= 1 && attempt <= run.info.Number && (run.only == 0 || run.only == attempt)
}

func (run *reading) place(attempt int) string {
	return fmt.Sprintf("%s/%d/%d", run.repository, run.info.ID, attempt)
}

func (run *reading) archive(artifact *held) string {
	return fmt.Sprintf("%s/%d", run.repository, artifact.ID)
}

// readRun reads the run records of one attempt of a run, or of all of them
// when only is zero. Given names, it takes the records of those jobs alone.
func (reader *Reader) readRun(ctx context.Context, repository string, info runInfo, only int, names map[string]bool) error {
	run, err := reader.open(ctx, repository, info, only, names)
	if err != nil {
		return err
	}
	if err := reader.take(ctx, run); err != nil {
		return err
	}
	reader.close(run)
	return nil
}

// open lists what GitHub holds of a run and selects the archives to take.
// An archive is asked for once: a later reading of the same run takes what
// an earlier one left.
func (reader *Reader) open(ctx context.Context, repository string, info runInfo, only int, names map[string]bool) (*reading, error) {
	if reader.attempts == nil {
		reader.attempts, reader.taken, reader.recording = map[string]int{}, map[string]string{}, map[string]bool{}
	}
	run := &reading{
		repository: repository, info: info, only: only, jobs: map[int][]jobInfo{},
		recorded: map[int]map[string]bool{}, expired: map[string]bool{}, unreadable: map[string]bool{},
		emptied: map[string]bool{}, seen: map[string]bool{}, remaining: maxTraces,
	}
	id := fmt.Sprint(info.ID)
	for attempt := 1; attempt <= info.Number; attempt++ {
		if !run.selected(attempt) {
			continue
		}
		listed, err := reader.listJobs(ctx, repository, id, attempt)
		if err != nil {
			return nil, err
		}
		run.jobs[attempt] = listed
		if _, known := reader.attempts[run.place(attempt)]; !known {
			reader.attempts[run.place(attempt)] = len(reader.History.Attempts)
			reader.History.Attempts = append(reader.History.Attempts, AttemptRead{
				Repository: repository, Run: info.ID, Attempt: attempt, Domain: info.domain(repository), Revision: info.Revision,
			})
			run.fresh = append(run.fresh, attempt)
		}
	}
	records, err := reader.listRecords(ctx, repository, id)
	if err != nil {
		return nil, err
	}
	for _, artifact := range records {
		job := artifact.job
		reader.recording[job] = true
		switch taken := reader.taken[run.archive(artifact)]; {
		case taken != "":
			run.unreadable[job] = run.unreadable[job] || taken == takenUnreadable
			run.emptied[job] = run.emptied[job] || taken == takenRead
		case names != nil && !names[job]:
		case artifact.Expired:
			run.expired[job] = true
		case artifact.Size > maxArchive:
			// Its size is known before it is asked for.
			run.unreadable[job], reader.taken[run.archive(artifact)] = true, takenUnreadable
			reader.History.Unavailable = append(reader.History.Unavailable, Unavailable{
				Run: info.ID, Job: job, Reason: fmt.Sprintf("its run records are %d MiB, more than a reading takes", artifact.Size>>20),
			})
		default:
			run.archives = append(run.archives, artifact)
		}
	}
	return run, nil
}

// take asks for the archives of the runs opened, a few at once whichever
// run they belong to, and reduces each to what its records settled before
// the next few are asked for.
func (reader *Reader) take(ctx context.Context, runs ...*reading) error {
	type owned struct {
		run      *reading
		artifact *held
	}
	var archives []owned
	for _, run := range runs {
		for _, artifact := range run.archives {
			archives = append(archives, owned{run, artifact})
		}
	}
	for arriving := range slices.Chunk(archives, 4) {
		err := ahead(len(arriving), func(index int) error {
			run, artifact := arriving[index].run, arriving[index].artifact
			// A failure is the archive's own: what it leaves unread is
			// accounted with its run.
			artifact.data, artifact.err = reader.get(ctx, run.repository, fmt.Sprintf("artifacts/%d/zip", artifact.ID), maxArchive)
			return ctx.Err()
		})
		if err != nil {
			return ctx.Err()
		}
		for _, archive := range arriving {
			reader.reduce(archive.run, archive.artifact)
		}
	}
	return nil
}

// reduce places the run records one archive holds and drops the archive.
func (reader *Reader) reduce(run *reading, artifact *held) {
	job, data, err := artifact.job, artifact.data, artifact.err
	artifact.data, artifact.err = nil, nil
	unavailable := func(entry Unavailable) {
		entry.Run, entry.Job = run.info.ID, job
		reader.History.Unavailable = append(reader.History.Unavailable, entry)
	}
	if err == nil && artifact.Digest != "" && artifact.Digest != fmt.Sprintf("sha256:%x", sha256.Sum256(data)) {
		err = fmt.Errorf("digest mismatch")
	}
	var records []trace.Record
	if err == nil {
		address := fmt.Sprintf("%s%s/actions/runs/%d/artifacts/%d", web, run.repository, run.info.ID, artifact.ID)
		records, err = readArchive(data, address, &run.remaining)
	}
	if err != nil {
		run.unreadable[job], reader.taken[run.archive(artifact)] = true, takenUnreadable
		unavailable(Unavailable{Reason: fmt.Sprintf("its run records could not be read: %v", err)})
		return
	}
	run.emptied[job], reader.taken[run.archive(artifact)] = true, takenRead
	for _, record := range records {
		header := record.Run.Header
		var attempt int
		if id, number, ok := strings.Cut(header.Attempt, "-"); !ok || id != fmt.Sprint(run.info.ID) {
			continue
		} else if _, err := fmt.Sscan(number, &attempt); err != nil {
			continue
		}
		if !run.selected(attempt) {
			// Another attempt's archive: a reading of that attempt asks
			// for it again.
			delete(reader.taken, run.archive(artifact))
			continue
		}
		if header.Job != job || run.seen[header.ID] {
			unavailable(Unavailable{Attempt: attempt, Reason: "its artifact holds another job's record or one read already"})
			continue
		}
		run.seen[header.ID] = true
		// Two jobs of one attempt can share a name. The record then belongs
		// to neither by name, and is told from both by its own identity.
		var named []jobInfo
		for _, candidate := range run.jobs[attempt] {
			if candidate.Name == job {
				named = append(named, candidate)
			}
		}
		if len(named) == 1 {
			record.JobID, record.JobURL = named[0].ID, named[0].URL
		}
		record.Domain = run.info.domain(run.repository)
		reader.History.Observed = append(reader.History.Observed, trace.Observe(record))
		if run.recorded[attempt] == nil {
			run.recorded[attempt] = map[string]bool{}
		}
		run.recorded[attempt][job] = true
		reader.History.Attempts[reader.attempts[run.place(attempt)]].Records++
	}
}

// close accounts for the failed jobs of a run's attempts that left no
// record the reading could place.
func (reader *Reader) close(run *reading) {
	for _, attempt := range run.fresh {
		for _, job := range run.jobs[attempt] {
			if !job.failed() || run.recorded[attempt][job.Name] || run.unreadable[job.Name] {
				continue
			}
			missing := Unavailable{Run: run.info.ID, Attempt: attempt, Job: job.Name, JobID: job.ID}
			switch {
			case run.expired[job.Name]:
				missing.Reason = "it " + conclusion(job.Conclusion) + " and its run records expired"
			case run.emptied[job.Name]:
				// The job's archive was read and placed nothing here: it
				// holds another attempt's record, or one in a form this
				// Collider no longer writes.
				missing.Reason = "it " + conclusion(job.Conclusion) + " and the run records GitHub lists for its job hold none of this attempt"
			default:
				// Whether a record is owed depends on what the job is: settle
				// decides once the reading has seen which jobs record.
				missing.Reason = "it " + conclusion(job.Conclusion) + " and GitHub lists no run record of it"
				reader.unrecorded = append(reader.unrecorded, missing)
				continue
			}
			reader.History.Unavailable = append(reader.History.Unavailable, missing)
		}
	}
}

func conclusion(value string) string {
	switch value {
	case "failure":
		return "failed"
	case "timed_out":
		return "timed out"
	}
	return "was " + value
}

// readArchive reads the run records in one job's artifact: each record's
// trace, and from its plan where each action's log is, for the logs the
// artifact holds. address is where a person finds the artifact.
func readArchive(data []byte, address string, remaining *int64) ([]trace.Record, error) {
	archive, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		return nil, err
	}
	held := map[string]bool{}
	plans := map[string]*zip.File{}
	for _, file := range archive.File {
		held[file.Name] = true
		if path.Base(file.Name) == "plan.json" {
			plans[path.Dir(file.Name)] = file
		}
	}
	var records []trace.Record
	for _, file := range archive.File {
		if path.Base(file.Name) != trace.File {
			continue
		}
		run, err := readTrace(file, remaining)
		if err != nil {
			return nil, err
		}
		directory := path.Dir(file.Name)
		record := trace.Record{Run: run, Source: address + " (" + directory + ")", Logs: map[string]string{}}
		if plan := plans[directory]; plan != nil {
			logs, err := readPlan(plan)
			if err != nil {
				return nil, err
			}
			for action, log := range logs {
				// A log the plan names and the artifact lacks is not there to
				// read; the record says so by naming none.
				if name := path.Join(directory, log); fs.ValidPath(name) && held[name] {
					record.Logs[action] = address + " (" + name + ")"
				}
			}
		}
		records = append(records, record)
	}
	return records, nil
}

func readPlan(file *zip.File) (map[string]string, error) {
	if !fs.ValidPath(file.Name) || !file.Mode().IsRegular() || file.UncompressedSize64 > maxPlan {
		return nil, fmt.Errorf("invalid or oversized plan entry")
	}
	reader, err := file.Open()
	if err != nil {
		return nil, err
	}
	defer reader.Close()
	data, err := io.ReadAll(io.LimitReader(reader, maxPlan+1))
	if err != nil || len(data) > maxPlan {
		return nil, fmt.Errorf("invalid or oversized plan entry")
	}
	var plan struct {
		Logs map[string]string `json:"logs"`
	}
	if err := json.Unmarshal(data, &plan); err != nil {
		return nil, fmt.Errorf("invalid plan entry")
	}
	return plan.Logs, nil
}

// ReadBranch reads the retained runs of a branch created since a moment,
// newest first: of each run in which a job failed, the records of the jobs
// that failed, from every attempt of the run. A run that passed in its only
// attempt holds no failed lane and is not opened. A pass in a job that
// never failed is found through Follow. The reading stops opening runs once
// it has made the requests its budget gives them and counts the runs left.
func (reader *Reader) ReadBranch(ctx context.Context, address string, since time.Time) error {
	parts := branchURL.FindStringSubmatch(address)
	if parts == nil {
		return fmt.Errorf("expected https://github.com/OWNER/REPO/tree/BRANCH")
	}
	repository, branch := parts[1], parts[2]
	window := &Window{Repository: repository, Branch: branch, Since: since.UTC(), Budget: reader.Budget}
	reader.History.Window = window
	defer reader.settle()
	var listed []runInfo
	query := url.Values{"branch": {branch}, "created": {">=" + since.UTC().Format(time.RFC3339)}, "per_page": {"100"}}
	for page := 1; ; page++ {
		if page > 10 {
			// GitHub lists a thousand results of a search and no more.
			window.Truncated = true
			break
		}
		query.Set("page", fmt.Sprint(page))
		data, err := reader.get(ctx, repository, "runs?"+query.Encode(), 64<<20)
		if err != nil {
			return err
		}
		var response struct {
			Runs []runInfo `json:"workflow_runs"`
		}
		if err := json.Unmarshal(data, &response); err != nil {
			return err
		}
		for _, run := range response.Runs {
			if run.domain(repository) == repository+"@"+branch && run.Number >= 1 {
				listed = append(listed, run)
			}
		}
		if len(response.Runs) < 100 {
			break
		}
	}
	slices.SortStableFunc(listed, func(a, b runInfo) int { return b.Created.Compare(a.Created) })
	var possible []runInfo
	for _, run := range listed {
		window.Runs++
		if run.Conclusion == "success" && run.Number == 1 {
			window.Passed++
			continue
		}
		possible = append(possible, run)
	}
	for batch := range slices.Chunk(possible, together) {
		// Newest first, the runs the budget still opens. A run opened is
		// read to its end.
		var opened []runInfo
		pending := 0
		for _, run := range batch {
			if reader.spent(true, pending) {
				break
			}
			opened = append(opened, run)
			pending += run.Number
		}
		window.Unread += len(batch) - len(opened)
		// A lane that fails fails its job, so the failures of a run are in
		// the records of the jobs that failed, and a rerun's pass is in the
		// records of the same job in another attempt.
		failed := make([]map[string]bool, len(opened))
		err := ahead(len(opened), func(index int) error {
			run, names := opened[index], map[string]bool{}
			for attempt := 1; attempt <= run.Number; attempt++ {
				jobs, err := reader.listJobs(ctx, repository, fmt.Sprint(run.ID), attempt)
				if err != nil {
					return err
				}
				for _, job := range jobs {
					if job.failed() {
						names[job.Name] = true
					}
				}
			}
			if len(names) == 0 {
				return nil
			}
			failed[index] = names
			_, err := reader.listRecords(ctx, repository, fmt.Sprint(run.ID))
			return err
		})
		if err != nil {
			return err
		}
		var runs []*reading
		for index, run := range opened {
			if failed[index] == nil {
				window.Clean++
				continue
			}
			// GitHub has answered: opening the run asks nothing further.
			reading, err := reader.open(ctx, repository, run, 0, failed[index])
			if err != nil {
				return err
			}
			runs = append(runs, reading)
		}
		if err := reader.take(ctx, runs...); err != nil {
			return err
		}
		for _, run := range runs {
			reader.close(run)
			window.Read++
		}
	}
	return nil
}

// Producer answers which run attempt built the product stored under a key:
// the attempt's address, or that nothing is stored under the key.
type Producer func(ctx context.Context, key string) (invocation string, stored bool, err error)

// Follow looks beyond a branch's failed runs for the pass of each lane that
// failed with none among them. A pass on the branch is stored under the
// lane's key with a proof naming the run attempt that built it, so produced
// answers where that pass ran, and the reader reads that run's records,
// those of every job. The returned notes say, by key, what was answered.
// The answer selects records to read and stands for none: only a record of
// the tests is a pass.
func (reader *Reader) Follow(ctx context.Context, unmatched []trace.LaneComparison, produced Producer) map[string]string {
	notes := map[string]string{}
	window := reader.History.Window
	for _, comparison := range unmatched {
		if window == nil || comparison.Domain != window.Repository+"@"+window.Branch || notes[comparison.Key] != "" {
			continue
		}
		invocation, stored, err := produced(ctx, comparison.Key)
		switch {
		case err != nil:
			notes[comparison.Key] = fmt.Sprintf("The product store could not name the run that built this key: %v", err)
		case !stored:
			notes[comparison.Key] = "The product store holds nothing under this key: no run of the branch has stored a pass of it."
		default:
			parts := runURL.FindStringSubmatch(invocation)
			if parts == nil || parts[3] == "" || parts[1] != window.Repository {
				notes[comparison.Key] = fmt.Sprintf("The product store names %q as what built this key, which is no run attempt of %s.", invocation, window.Repository)
				continue
			}
			notes[comparison.Key] = "The product store's record of this key was built by " + invocation + "."
			if reader.spent(false, 0) {
				notes[comparison.Key] += fmt.Sprintf(" That run's records are unread: the reading had made its %d requests.", reader.Budget)
				continue
			}
			// Every record of the run is read: which job ran the lane there
			// is what the records say.
			if err := reader.readAddressed(ctx, parts[1], parts[2], 0); err != nil {
				notes[comparison.Key] += fmt.Sprintf(" Its run records could not be read: %v", err)
			}
		}
	}
	reader.settle()
	return notes
}

// Write prints what the reading covered.
func (history History) Write(output io.Writer) {
	runs := map[int64]bool{}
	records := 0
	for _, attempt := range history.Attempts {
		runs[attempt.Run] = true
		records += attempt.Records
	}
	fmt.Fprintf(output, "read %d run records of %d attempts of %d hosted runs\n", records, len(history.Attempts), len(runs))
	if window := history.Window; window != nil {
		fmt.Fprintf(output, "window: %s@%s since %s: %d runs, %d passed in their only attempt, %d ended with no failed job, %d read, %d unread, in %d requests\n",
			window.Repository, window.Branch, window.Since.Format(time.RFC3339), window.Runs, window.Passed, window.Clean, window.Read, window.Unread, window.Requests)
		if window.Unread > 0 {
			fmt.Fprintf(output, "  the %d oldest runs with a possible failure are unread: the branch's runs had taken their %d of the reading's %d requests\n",
				window.Unread, window.Budget-window.Budget/6, window.Budget)
		}
		if window.Truncated {
			fmt.Fprintln(output, "  GitHub lists no more than a thousand runs: older ones in the window are unlisted")
		}
	}
}

// WriteUnavailable lists the evidence the reading could not take.
func (history History) WriteUnavailable(output io.Writer) {
	for _, missing := range history.Unavailable {
		fmt.Fprintf(output, "unavailable: %s\n", missing.describe())
	}
}

func (missing Unavailable) describe() string {
	place := fmt.Sprintf("run %d", missing.Run)
	if missing.Attempt != 0 {
		place += fmt.Sprintf(" attempt %d", missing.Attempt)
	}
	if missing.Job != "" {
		place += " job " + missing.Job
		if missing.JobID != 0 {
			place += fmt.Sprintf(" (%d)", missing.JobID)
		}
	}
	return place + ": " + missing.Reason
}

// WriteMarkdown prints the same for a job summary.
func (history History) WriteMarkdown(output io.Writer) {
	runs := map[int64]bool{}
	records := 0
	for _, attempt := range history.Attempts {
		runs[attempt.Run] = true
		records += attempt.Records
	}
	if window := history.Window; window != nil {
		fmt.Fprintf(output, "The comparison covers the runs of `%s@%s` created since %s: %d runs, of which %d passed in their only attempt and %d ended with no failed job. It read %d run records from %d attempts of the other %d runs.\n",
			window.Repository, window.Branch, window.Since.Format(time.RFC3339), window.Runs, window.Passed, window.Clean,
			records, len(history.Attempts), window.Read)
		if window.Unread > 0 {
			fmt.Fprintf(output, "\nThe %d oldest runs with a possible failure are unread: the branch's runs had taken their %d of the reading's %d requests.\n",
				window.Unread, window.Budget-window.Budget/6, window.Budget)
		}
		if window.Truncated {
			fmt.Fprintln(output, "\nGitHub lists no more than a thousand runs: older ones in the window are unlisted.")
		}
	} else {
		fmt.Fprintf(output, "The comparison read %d run records from %d attempts of %d hosted runs.\n", records, len(history.Attempts), len(runs))
	}
}

// WriteUnavailableMarkdown lists the evidence the reading could not take,
// the first limit pieces of it: a job's summary has room for the lanes
// before it, and the comparison's JSON holds every piece.
func (history History) WriteUnavailableMarkdown(output io.Writer, limit int) {
	if len(history.Unavailable) == 0 {
		return
	}
	fmt.Fprintf(output, "\n#### Unavailable, and never counted as a pass\n\n")
	for index, missing := range history.Unavailable {
		if index == limit {
			fmt.Fprintf(output, "\n%d more are unavailable. The comparison's JSON lists each.\n", len(history.Unavailable)-limit)
			break
		}
		fmt.Fprintf(output, "- %s\n", missing.describe())
	}
}
