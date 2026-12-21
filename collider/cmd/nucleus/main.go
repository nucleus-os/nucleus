// Command nucleus builds applications with the SDK selected by SwiftPM.
package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"slices"
	"syscall"

	"github.com/nucleus-os/nucleus/collider/internal/nucleusbuild"
)

func main() {
	if err := execute(os.Args[1:]); err != nil {
		if err == flag.ErrHelp {
			return
		}
		if slices.Contains(os.Args[1:], "--json") {
			json.NewEncoder(os.Stdout).Encode(map[string]string{"error": err.Error()})
		} else {
			fmt.Fprintln(os.Stderr, "nucleus:", err)
		}
		os.Exit(1)
	}
}

func execute(args []string) error {
	if len(args) == 1 && (args[0] == "--help" || args[0] == "-h") {
		fmt.Println("Usage: nucleus build --platform android [--json]")
		return nil
	}
	if len(args) == 0 || args[0] != "build" {
		return fmt.Errorf("usage: nucleus build --platform android [--json]")
	}
	flags := flag.NewFlagSet("build", flag.ContinueOnError)
	platform := flags.String("platform", "", "target platform (android)")
	machine := flags.Bool("json", false, "print the APK result as JSON")
	if err := flags.Parse(args[1:]); err != nil {
		return err
	}
	if *platform != "android" || flags.NArg() != 0 {
		return fmt.Errorf("usage: nucleus build --platform android [--json]")
	}
	project, err := os.Getwd()
	if err != nil {
		return err
	}
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	result, err := nucleusbuild.Build(ctx, project)
	if err != nil {
		return err
	}
	if *machine {
		return json.NewEncoder(os.Stdout).Encode(result)
	}
	fmt.Printf("%s\n%s  SDK %s  SHA-256 %s\n", result.APK, result.ApplicationID, result.SDK, result.SHA256)
	return nil
}
