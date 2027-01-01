package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/acquire"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/cache"
)

// The test binary stands in for Collider processes that share a cache.
// standIn names the kind: "collider" runs the command line in standInArguments
// as the program does, "reader" does what a recipe does with a pinned
// download, from the origin and digest the other two variables name, and
// "digester" is a swift-api-digester that finds one function removed.
const (
	standIn          = "COLLIDER_TEST_STAND_IN"
	standInArguments = "COLLIDER_TEST_ARGUMENTS"
	standInURL       = "COLLIDER_TEST_URL"
	standInDigest    = "COLLIDER_TEST_SHA256"
)

func TestMain(m *testing.M) {
	switch os.Getenv(standIn) {
	case "collider":
		os.Args = append([]string{"collider"}, strings.Fields(os.Getenv(standInArguments))...)
		main()
		os.Exit(0)
	case "reader":
		os.Exit(read(os.Getenv(standInURL), os.Getenv(standInDigest)))
	case "digester":
		fmt.Println("x: error: API breakage: func area() has been removed [#api-digester-breaking-change]")
		os.Exit(1)
	}
	os.Exit(m.Run())
}

// read leases a pinned download as a recipe does, says so, and then follows
// its standard input: "verify" checks the leased bytes against their digest,
// and "release" ends the lease and the process.
func read(url, digest string) int {
	fmt.Println("started")
	lease, err := acquire.Fetch(context.Background(), url, digest)
	if err != nil {
		fmt.Println("failed", err)
		return 1
	}
	fmt.Println("leased", lease.Path)
	commands := bufio.NewScanner(os.Stdin)
	for commands.Scan() {
		switch commands.Text() {
		case "verify":
			if data, err := os.ReadFile(lease.Path); err != nil || sum(data) != digest {
				fmt.Println("damaged", err)
			} else {
				fmt.Println("verified")
			}
		case "release":
			lease.Release()
			fmt.Println("released")
			return 0
		}
	}
	// The test went away.
	if err := commands.Err(); err != nil {
		fmt.Fprintln(os.Stderr, err)
	}
	return 1
}

func sum(data []byte) string {
	digest := sha256.Sum256(data)
	return hex.EncodeToString(digest[:])
}

// origin serves the pinned files and counts each one's downloads. It holds
// the first download of "leased" until every reader has started, and sends
// half of the first download of "stalled" and no more.
type origin struct {
	files map[string][]byte

	mutex     sync.Mutex
	downloads map[string]int

	started chan struct{}
	partial chan struct{}
}

func (o *origin) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	name := strings.TrimPrefix(r.URL.Path, "/")
	data, ok := o.files[name]
	if !ok {
		http.NotFound(w, r)
		return
	}
	o.mutex.Lock()
	o.downloads[name]++
	download := o.downloads[name]
	o.mutex.Unlock()
	switch {
	case name == "leased":
		select {
		case <-o.started:
		case <-r.Context().Done():
			return
		}
	case name == "stalled" && download == 1:
		w.Header().Set("Content-Length", fmt.Sprint(len(data)))
		_, _ = w.Write(data[:len(data)/2])
		w.(http.Flusher).Flush()
		close(o.partial)
		// The rest goes unsent until the installer is gone.
		<-r.Context().Done()
		return
	}
	_, _ = w.Write(data)
}

func (o *origin) count(name string) int {
	o.mutex.Lock()
	defer o.mutex.Unlock()
	return o.downloads[name]
}

// participant is one stand-in Collider process.
type participant struct {
	name    string
	command *exec.Cmd
	input   io.WriteCloser
	lines   chan string
	exited  chan struct{}
	failure error

	mutex  sync.Mutex
	errors bytes.Buffer
}

func (p *participant) Write(data []byte) (int, error) {
	p.mutex.Lock()
	defer p.mutex.Unlock()
	return p.errors.Write(data)
}

func (p *participant) diagnostics() string {
	p.mutex.Lock()
	defer p.mutex.Unlock()
	return p.errors.String()
}

// contention is the cache several processes share, and the origin of what
// they install in it.
type contention struct {
	t      *testing.T
	ctx    context.Context
	cache  string
	home   string
	origin string
}

// environment is a stand-in's: the shared cache, and an account of its own
// so that nothing reaches the cache of the user running the test.
func (c *contention) environment(variables ...string) []string {
	return append(append(os.Environ(),
		cache.Isolated+"="+c.cache, "HOME="+c.home, "XDG_CACHE_HOME="+filepath.Join(c.home, ".cache"), "LocalAppData="+c.home), variables...)
}

// reader starts a process that leases file from the origin, in a working
// directory of its own.
func (c *contention) reader(name, file string, data []byte) *participant {
	c.t.Helper()
	p := &participant{name: name, lines: make(chan string, 16), exited: make(chan struct{})}
	p.command = exec.Command(os.Args[0], "-test.run=^$")
	p.command.Dir = c.t.TempDir()
	p.command.Env = c.environment(standIn+"=reader", standInURL+"="+c.origin+"/"+file, standInDigest+"="+sum(data))
	p.command.Stderr = p
	input, err := p.command.StdinPipe()
	if err != nil {
		c.t.Fatal(err)
	}
	output, err := p.command.StdoutPipe()
	if err != nil {
		c.t.Fatal(err)
	}
	p.input = input
	if err := p.command.Start(); err != nil {
		c.t.Fatal(err)
	}
	go func() {
		lines := bufio.NewScanner(output)
		for lines.Scan() {
			p.lines <- lines.Text()
		}
		p.failure = errors.Join(lines.Err(), p.command.Wait())
		close(p.lines)
		close(p.exited)
	}()
	c.t.Cleanup(func() {
		_ = p.command.Process.Kill()
		<-p.exited
	})
	return p
}

// expect returns what follows prefix on the process's next line, and fails
// the test, naming the process, if it says something else, exits, or is
// still silent when the test's time is up.
func (c *contention) expect(p *participant, prefix string) string {
	c.t.Helper()
	select {
	case line, ok := <-p.lines:
		if !ok {
			c.t.Fatalf("%s exited before saying %q: %v\n%s", p.name, prefix, p.failure, p.diagnostics())
		}
		rest, ok := strings.CutPrefix(line, prefix)
		if !ok {
			c.t.Fatalf("%s said %q, not %q\n%s", p.name, line, prefix, p.diagnostics())
		}
		return rest
	case <-c.ctx.Done():
		c.t.Fatalf("%s is stuck before saying %q\n%s", p.name, prefix, p.diagnostics())
	}
	return ""
}

// verify has the process check the bytes it holds against their digest.
func (c *contention) verify(p *participant) {
	c.t.Helper()
	if _, err := io.WriteString(p.input, "verify\n"); err != nil {
		c.t.Fatalf("%s: %v", p.name, err)
	}
	c.expect(p, "verified")
}

// release ends the process's lease, and the process.
func (c *contention) release(p *participant) {
	c.t.Helper()
	if _, err := io.WriteString(p.input, "release\n"); err != nil {
		c.t.Fatalf("%s: %v", p.name, err)
	}
	c.expect(p, "released")
	c.exit(p)
	if p.failure != nil {
		c.t.Fatalf("%s: %v\n%s", p.name, p.failure, p.diagnostics())
	}
}

// exit waits for the process to end.
func (c *contention) exit(p *participant) {
	c.t.Helper()
	select {
	case <-p.exited:
	case <-c.ctx.Done():
		c.t.Fatalf("%s is stuck exiting\n%s", p.name, p.diagnostics())
	}
}

// prune runs `collider cache prune --budget 0` on the shared cache and
// returns the bytes it reports the cache still holds.
func (c *contention) prune() int64 {
	c.t.Helper()
	command := exec.CommandContext(c.ctx, os.Args[0], "-test.run=^$")
	command.Dir = c.t.TempDir()
	command.Env = c.environment(standIn+"=collider", standInArguments+"=cache prune --budget 0")
	output, err := command.CombinedOutput()
	if err != nil {
		c.t.Fatalf("collider cache prune --budget 0: %v\n%s", err, output)
	}
	var held int64
	if _, err := fmt.Sscanf(string(output), "the account cache holds %d bytes", &held); err != nil {
		c.t.Fatalf("collider cache prune --budget 0 printed %q", output)
	}
	return held
}

// files returns the cache's files and their sizes, by path.
func (c *contention) files() map[string]int64 {
	c.t.Helper()
	files := map[string]int64{}
	err := filepath.WalkDir(c.cache, func(path string, entry fs.DirEntry, err error) error {
		// An installer and a prune remove files while the cache is read.
		if err != nil || entry.IsDir() {
			return nil
		}
		// Windows updates the size a directory lists when the file closes.
		if info, err := os.Lstat(path); err == nil {
			files[path] = info.Size()
		}
		return nil
	})
	if err != nil {
		c.t.Fatal(err)
	}
	return files
}

// staged returns the bytes the cache holds outside its entries, which are
// the paths given: what an installer has written so far.
func (c *contention) staged(entries ...string) int64 {
	c.t.Helper()
	files := c.files()
	for _, entry := range entries {
		delete(files, entry)
	}
	var staged int64
	for _, size := range files {
		staged += size
	}
	return staged
}

// intact checks the file at path against data.
func (c *contention) intact(path string, data []byte) {
	c.t.Helper()
	if held, err := os.ReadFile(path); err != nil || sum(held) != sum(data) {
		c.t.Fatalf("%s does not hold its pinned bytes: %v", path, err)
	}
}

// Collider processes that share one cache from working directories of their
// own: readers of one download install it once and keep its bytes while
// prunes to nothing take the idle entry beside it, a reader waiting on an
// installer that dies halfway installs the whole file itself and never sees
// the half, and a prune after the last lease leaves the cache empty.
func TestProcessesShareACacheThroughPruningAndAnInstallersDeath(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	pinned := func(seed byte, size int) []byte {
		data := make([]byte, size)
		for i := range data {
			data[i] = seed + byte(i>>3)*31
		}
		return data
	}
	files := &origin{
		files:     map[string][]byte{"leased": pinned(1, 256<<10), "idle": pinned(2, 64<<10), "stalled": pinned(3, 1<<20)},
		downloads: map[string]int{},
		started:   make(chan struct{}),
		partial:   make(chan struct{}),
	}
	server := httptest.NewServer(files)
	// The processes go first, so no download holds the server open.
	t.Cleanup(server.Close)
	c := &contention{t: t, ctx: ctx, cache: t.TempDir(), home: t.TempDir(), origin: server.URL}

	// Several readers want one download at once, and one entry stays idle.
	var readers []*participant
	for reader := range 4 {
		readers = append(readers, c.reader(fmt.Sprintf("reader %d", reader), "leased", files.files["leased"]))
	}
	for _, reader := range readers {
		c.expect(reader, "started")
	}
	close(files.started)
	leased := c.expect(readers[0], "leased ")
	for _, reader := range readers[1:] {
		if path := c.expect(reader, "leased "); path != leased {
			t.Fatalf("%s leased %s, not %s", reader.name, path, leased)
		}
	}
	if installs := files.count("leased"); installs != 1 {
		t.Fatalf("the readers installed their download %d times", installs)
	}
	bystander := c.reader("idle reader", "idle", files.files["idle"])
	c.expect(bystander, "started")
	idle := c.expect(bystander, "leased ")
	c.release(bystander)

	// Prunes to nothing take the idle entry and never the leased one.
	for round := range 3 {
		if held := c.prune(); held <= 0 {
			t.Fatalf("prune %d: the cache holds %d bytes under four leases", round, held)
		}
		if _, err := os.Stat(idle); !os.IsNotExist(err) {
			t.Fatalf("prune %d kept the idle entry: %v", round, err)
		}
		for _, reader := range readers {
			c.verify(reader)
		}
		c.intact(leased, files.files["leased"])
	}

	// An installer writes half of another download and stalls, with a reader
	// waiting on it.
	stalled := filepath.Join(filepath.Dir(leased), sum(files.files["stalled"]))
	half := int64(len(files.files["stalled"]) / 2)
	installer := c.reader("installer", "stalled", files.files["stalled"])
	c.expect(installer, "started")
	select {
	case <-files.partial:
	case <-ctx.Done():
		t.Fatalf("the installer never asked for its download\n%s", installer.diagnostics())
	}
	written := func() int64 { return c.staged(leased) }
	tick := time.NewTicker(5 * time.Millisecond)
	defer tick.Stop()
	for written() != half {
		select {
		case <-tick.C:
		case <-ctx.Done():
			t.Fatalf("the installer wrote %d of the %d bytes it was sent", written(), half)
		}
	}
	waiter := c.reader("waiting reader", "stalled", files.files["stalled"])
	c.expect(waiter, "started")
	// A prune leaves what a live installer has written, and no reader is
	// given it.
	c.prune()
	if written() != half {
		t.Fatalf("a prune during the installation left %d of %d staged bytes", written(), half)
	}
	if _, err := os.Stat(stalled); !os.IsNotExist(err) {
		t.Fatalf("half a download is in place as an entry: %v", err)
	}
	select {
	case line := <-waiter.lines:
		t.Fatalf("the waiting reader said %q while the installer held the entry", line)
	default:
	}
	if downloads := files.count("stalled"); downloads != 1 {
		t.Fatalf("%d downloads while the installer held the entry", downloads)
	}

	// Only the installer dies. The waiting reader installs the whole file.
	if err := installer.command.Process.Kill(); err != nil {
		t.Fatal(err)
	}
	c.exit(installer)
	if recovered := c.expect(waiter, "leased "); recovered != stalled {
		t.Fatalf("the waiting reader leased %s, not %s", recovered, stalled)
	}
	c.verify(waiter)
	c.intact(stalled, files.files["stalled"])
	if downloads := files.count("stalled"); downloads != 2 {
		t.Fatalf("the interrupted download was installed after %d downloads", downloads)
	}
	for _, reader := range readers {
		c.verify(reader)
	}

	// After the last lease a prune leaves nothing: no entry, no staging and
	// no lock file.
	for _, reader := range append(readers, waiter) {
		c.release(reader)
	}
	if held := c.prune(); held != 0 {
		t.Fatalf("after the last lease the cache holds %d bytes", held)
	}
	for path := range c.files() {
		t.Errorf("after the last lease the cache still holds %s", path)
	}
	if leasedInstalls, idleInstalls := files.count("leased"), files.count("idle"); leasedInstalls != 1 || idleInstalls != 1 {
		t.Fatalf("installed the leased file %d times and the idle one %d times", leasedInstalls, idleInstalls)
	}
}
