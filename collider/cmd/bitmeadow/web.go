package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowbuild"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowdoctor"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowrun"
)

func printDoctor(report bitmeadowdoctor.Report, machine bool) error {
	if machine {
		if err := json.NewEncoder(os.Stdout).Encode(report); err != nil {
			return err
		}
	} else {
		for _, item := range report.Checks {
			message := item.Path
			if item.Problem != "" {
				message = item.Problem
			}
			fmt.Printf("%s\t%s\n", item.Name, message)
		}
	}
	if !report.Ready {
		return reported
	}
	return nil
}

func runWeb(ctx context.Context, project, archive, capture string, check, machine bool) error {
	if capture != "" {
		if _, err := os.Lstat(capture); err == nil {
			return fmt.Errorf("choose a new capture path, %s already exists", capture)
		} else if !os.IsNotExist(err) {
			return err
		}
	}
	dir, err := os.MkdirTemp("", "bitmeadow-site-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	build, err := bitmeadowbuild.BuildWeb(ctx, project, filepath.Join(dir, "site"), archive)
	if err != nil {
		return err
	}
	result := struct {
		SDK       string `json:"sdk"`
		Revision  string `json:"revision"`
		URL       string `json:"url,omitempty"`
		Presented bool   `json:"presented,omitempty"`
		Capture   string `json:"capture,omitempty"`
	}{SDK: build.SDK, Revision: build.Revision}
	err = bitmeadowrun.Web(ctx, build.Site, check, capture, func(url string) error {
		result.URL = url
		if machine {
			return json.NewEncoder(os.Stdout).Encode(result)
		}
		fmt.Printf("Serving %s until interrupted\n", url)
		return nil
	})
	if err != nil || !check {
		return err
	}
	result.Presented = true
	result.Capture = capture
	if machine {
		return json.NewEncoder(os.Stdout).Encode(result)
	}
	fmt.Println("Chromium presented the first Web frame")
	if capture != "" {
		fmt.Println(capture)
	}
	return nil
}
