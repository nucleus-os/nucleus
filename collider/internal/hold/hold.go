// Package hold arbitrates between commands for what they cannot all use at
// once: a checkout, the machine's quiet, the test seat. A run holds a
// resource shared, beside others that share it, or alone. Kernel locks carry
// the holds, so a run that dies releases what it held.
package hold

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"time"

	"github.com/nucleus-os/nucleus/collider/internal/cache"
)

// Machine is the whole machine: every action shares it, and a measurement
// has it alone.
const Machine = "machine"

// checkout is the resource a command holds in its own checkout.
const checkout = "checkout"

// Set is a directory of resources and of the records of who holds them.
type Set struct{ root string }

// Account is the machine's resources, which every checkout of this account
// shares.
func Account() (Set, error) {
	root, err := cache.AccountRoot()
	if err != nil {
		return Set{}, err
	}
	return Set{root: filepath.Join(root, "holds")}, nil
}

// Request asks for a resource.
type Request struct {
	Resource string
	// Shared holds the resource beside others that share it.
	Shared bool
	// Checkout and Work tell whoever waits what holds the resource.
	Checkout string
	Work     string
}

// Holder is a request another run can see: one that holds its resource, or
// one that waits for it.
type Holder struct {
	Request
	PID     int
	Waiting bool
	Since   time.Time
}

// String names the holder for a person who waits for it.
func (h Holder) String() string {
	return fmt.Sprintf("%s in %s (for %s)", h.Work, filepath.Base(h.Checkout), time.Since(h.Since).Round(time.Second))
}

// Waiting is what a run says while holders keep it from resource.
func Waiting(resource string, holders []Holder) string {
	const named = 3
	var names []string
	for _, holder := range holders[:min(named, len(holders))] {
		names = append(names, holder.String())
	}
	if more := len(holders) - named; more > 0 {
		names = append(names, fmt.Sprintf("%d more", more))
	}
	if len(names) == 0 {
		// The holder let go, or has yet to record itself.
		names = []string{"another run"}
	}
	return fmt.Sprintf("waiting for the %s behind %s", resource, strings.Join(names, ", "))
}

// Checkout takes the checkout at workspace for one command.
func Checkout(ctx context.Context, workspace string, busy func([]Holder)) (func(), error) {
	set := Set{root: filepath.Join(workspace, ".nucleus", "holds")}
	return set.Take(ctx, Request{Resource: checkout, Checkout: workspace, Work: strings.Join(append([]string{"collider"}, os.Args[1:]...), " ")}, busy)
}

const (
	lockSuffix   = ".lock"
	gateSuffix   = ".gate"
	holderSuffix = ".holder"
	interval     = 50 * time.Millisecond
)

// Take waits for the resource and returns what releases it. When it cannot
// have the resource at once it calls busy, once, with the requests it waits
// for. Requests pass a gate in turn, and one that waits to be alone keeps the
// gate closed: those that share the resource then finish, and none joins
// them, so a stream of them cannot hold it off. The lock files stay, so every
// request coordinates on the same inodes.
func (s Set) Take(ctx context.Context, request Request, busy func([]Holder)) (func(), error) {
	name := request.Resource
	if name == "" || strings.ContainsAny(name, `/\`) || strings.HasPrefix(name, ".") {
		return nil, fmt.Errorf("invalid resource name %q", name)
	}
	if err := os.MkdirAll(s.root, 0700); err != nil {
		return nil, err
	}
	gate, err := s.open(name + gateSuffix)
	if err != nil {
		return nil, err
	}
	defer gate.Close()
	resource, err := s.open(name + lockSuffix)
	if err != nil {
		return nil, err
	}
	how := syscall.LOCK_EX
	if request.Shared {
		how = syscall.LOCK_SH
	}
	var waiting *os.File
	wait := func() error {
		if waiting != nil {
			return nil
		}
		holders, err := s.holders(name)
		if err != nil {
			return err
		}
		if waiting, err = s.record(request, true); err != nil {
			return err
		}
		busy(slices.DeleteFunc(holders, func(h Holder) bool { return request.Shared && h.Shared }))
		return nil
	}
	err = lock(ctx, gate, how, wait)
	if err == nil {
		err = lock(ctx, resource, how, wait)
	}
	if waiting != nil {
		erase(waiting)
	}
	if err != nil {
		resource.Close()
		return nil, fmt.Errorf("hold %s: %w", name, err)
	}
	held, err := s.record(request, false)
	if err != nil {
		resource.Close()
		return nil, err
	}
	return func() {
		erase(held)
		resource.Close()
	}, nil
}

// Holders are the live requests for every resource of the set, by resource
// and then age.
func (s Set) Holders() ([]Holder, error) { return s.holders("") }

func (s Set) holders(resource string) ([]Holder, error) {
	paths, err := filepath.Glob(filepath.Join(s.root, "*"+holderSuffix))
	if err != nil {
		return nil, err
	}
	var holders []Holder
	for _, path := range paths {
		file, err := os.Open(path)
		if err != nil {
			continue
		}
		var holder Holder
		// Its writer locks a record for as long as the request lives, so
		// one that can be locked was left by a run that died.
		if syscall.Flock(int(file.Fd()), syscall.LOCK_SH|syscall.LOCK_NB) == nil {
			os.Remove(path)
		} else if json.NewDecoder(file).Decode(&holder) == nil && (resource == "" || holder.Resource == resource) {
			holders = append(holders, holder)
		}
		file.Close()
	}
	slices.SortFunc(holders, func(a, b Holder) int {
		if order := strings.Compare(a.Resource, b.Resource); order != 0 {
			return order
		}
		return a.Since.Compare(b.Since)
	})
	return holders, nil
}

// record publishes the request and returns its file, locked. It takes its
// name once locked and written, so a reader never finds half of one.
func (s Set) record(request Request, waiting bool) (*os.File, error) {
	file, err := os.CreateTemp(s.root, "record-*")
	if err != nil {
		return nil, err
	}
	err = syscall.Flock(int(file.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
	if err == nil {
		err = json.NewEncoder(file).Encode(Holder{Request: request, PID: os.Getpid(), Waiting: waiting, Since: time.Now()})
	}
	if err == nil {
		err = os.Rename(file.Name(), file.Name()+holderSuffix)
	}
	if err != nil {
		os.Remove(file.Name())
		file.Close()
		return nil, err
	}
	return file, nil
}

func erase(record *os.File) {
	os.Remove(record.Name() + holderSuffix)
	record.Close()
}

func (s Set) open(name string) (*os.File, error) {
	return os.OpenFile(filepath.Join(s.root, name), os.O_CREATE|os.O_RDWR, 0600)
}

// lock takes how on file. When another request has it, lock calls wait and
// then tries again until it succeeds or ctx ends.
func lock(ctx context.Context, file *os.File, how int, wait func() error) error {
	err := syscall.Flock(int(file.Fd()), how|syscall.LOCK_NB)
	if !errors.Is(err, syscall.EWOULDBLOCK) {
		return err
	}
	if err := wait(); err != nil {
		return err
	}
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-ticker.C:
		}
		err := syscall.Flock(int(file.Fd()), how|syscall.LOCK_NB)
		if !errors.Is(err, syscall.EWOULDBLOCK) {
			return err
		}
	}
}
