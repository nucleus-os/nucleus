package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowbuild"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/sdkcandidate"
)

func sdkCommand(ctx context.Context, args []string) error {
	project, err := os.Getwd()
	if err != nil {
		return err
	}
	flags := flag.NewFlagSet("sdk "+args[0], flag.ContinueOnError)
	machine := flags.Bool("json", false, "print selection as JSON")
	trust := flags.String("trust-sdk", "", "authorize one PR run or local digest")
	var s sdkcandidate.Selection
	switch args[0] {
	case "use":
		if len(args) < 2 {
			return fmt.Errorf("sdk use requires a selector")
		}
		if err := flags.Parse(args[2:]); err != nil {
			return err
		}
		if flags.NArg() != 0 {
			return fmt.Errorf("unexpected sdk use arguments")
		}
		s, err = sdkcandidate.Environment().Select(ctx, args[1], *trust)
		if err == nil {
			err = sdkcandidate.Save(project, s)
		}
	case "status", "reset":
		if err := flags.Parse(args[1:]); err != nil {
			return err
		}
		if flags.NArg() != 0 || *trust != "" {
			return fmt.Errorf("unexpected sdk arguments")
		}
		if args[0] == "reset" {
			err = sdkcandidate.Reset(project)
		} else {
			s, err = sdkcandidate.Load(project)
		}
	default:
		return fmt.Errorf("%s", usage)
	}
	if err != nil {
		return err
	}
	pin, _ := bitmeadowbuild.Selection(project)
	cached, err := s.Cached(ctx)
	if err != nil {
		return err
	}
	if *machine {
		return json.NewEncoder(os.Stdout).Encode(map[string]any{"published": pin, "candidate": s, "cached": cached})
	}
	if s.ID == "" {
		fmt.Printf("SwiftPM %s %s\n", pin.Version, pin.Revision)
	} else {
		fmt.Printf("%s %s %s (%s), cached %v\n", s.Selector, s.ID, s.Index.Revision, s.Index.Event, cached)
	}
	return nil
}

func override(ctx context.Context, platform, selector, trust, archive string, proton bool) (context.Context, func(), error) {
	project, err := os.Getwd()
	if err != nil {
		return ctx, nil, err
	}
	var s sdkcandidate.Selection
	if selector == "" {
		if trust != "" {
			return ctx, nil, fmt.Errorf("--trust-sdk requires --sdk")
		}
		if os.Getenv("CI") != "" {
			return ctx, func() {}, nil
		}
		if _, err := os.Stat(filepath.Join(project, "Package.swift")); os.IsNotExist(err) {
			return ctx, func() {}, nil
		}
		s, err = sdkcandidate.Load(project)
		if err != nil {
			return ctx, nil, err
		}
		if s.ID == "" {
			return ctx, func() {}, nil
		}
	}
	if archive != "" {
		return ctx, nil, fmt.Errorf("--archive conflicts with the SDK override")
	}
	github := sdkcandidate.Environment()
	if selector != "" {
		s, err = github.Select(ctx, selector, trust)
		if err != nil {
			return ctx, nil, err
		}
	}
	if s.Local != "" {
		fmt.Fprintf(os.Stderr, "Local SDK %s %s\n", s.Local, s.Index.Assembly)
	} else {
		fmt.Fprintf(os.Stderr, "SDK %s %s (%s run %d/%d)\n", s.Selector, s.Index.Revision, s.Index.Event, s.Index.Run, s.Index.Attempt)
	}
	lease, err := github.Archive(ctx, s, platform)
	if err != nil {
		return ctx, nil, err
	}
	defer lease.Release()
	return bitmeadowbuild.WithCandidate(ctx, s, project, platform, filepath.Join(lease.Path, "sdk.tar"), proton)
}
